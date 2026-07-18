import SwiftUI
import UIKit

/// Host's waiting room: shows the share code + QR, the roster, and lets
/// the host configure roles, time limit, ping frequency, and the play
/// area before starting.
struct HostLobbyView: View {
  @ObservedObject var coordinator: AppCoordinator
  @ObservedObject var gameVM: GameViewModel
  @ObservedObject private var locationService = LocationService.shared
  @Environment(\.openURL) private var openURL

  @State private var showBoundarySetup = false
  @State private var seekerCount: Double = 1
  @State private var timeLimit: Double = 600
  @State private var pingFrequency: Double = 15
  @State private var showStartError = false
  @State private var showCancelConfirmation = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 20) {
          ConnectionStatusBanner(
            state: gameVM.connectionState,
            status: gameVM.connectionStatus,
            queuedCount: gameVM.queuedReliableMessageCount,
            onRetry: gameVM.retryConnection
          )

          shareCodeCard

          rosterCard

          settingsCard

          boundaryCard

          startButton

          leaveButton
        }
        .padding(16)
      }
      .background(Color(.systemGroupedBackground))
      .navigationTitle("Your Lobby")
      .navigationBarTitleDisplayMode(.inline)
    }
    .sheet(isPresented: $showBoundarySetup) {
      BoundarySetupView(gameVM: gameVM)
    }
    .onAppear {
      seekerCount = Double(max(1, gameVM.game.seekerCount))
      timeLimit = gameVM.game.timeLimit
      pingFrequency = gameVM.game.pingFrequency
    }
    .onChange(of: gameVM.game.seekerCount) { _, value in
      seekerCount = Double(value)
    }
    .onChange(of: gameVM.game.players.count) { _, playerCount in
      let maximum = max(1, playerCount - 1)
      seekerCount = Double(min(max(Int(seekerCount), 1), maximum))
    }
    .alert("Can't Start Game", isPresented: $showStartError) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(gameVM.startError ?? "Check the game setup and try again.")
    }
    .confirmationDialog(
      "Cancel this lobby?",
      isPresented: $showCancelConfirmation,
      titleVisibility: .visible
    ) {
      Button("Keep Lobby Open", role: .cancel) {}
      Button("Cancel Game", role: .destructive) { coordinator.leave() }
    } message: {
      Text("Everyone in the lobby will be disconnected.")
    }
  }

  // MARK: - Cards

  private var shareCodeCard: some View {
    VStack(spacing: 16) {
      Text("Share this code with friends anywhere")
        .font(.system(size: 13, weight: .medium, design: .rounded))
        .foregroundStyle(.secondary)

      Text(gameVM.game.shareCode)
        .font(.system(size: 44, weight: .heavy, design: .rounded))
        .tracking(4)
        .foregroundStyle(.primary)
        .accessibilityLabel(
          "Share code \(gameVM.game.shareCode.map(String.init).joined(separator: " "))")

      QRCodeView(code: gameVM.game.shareCode)
        .frame(width: 200, height: 200)

      ShareLink(
        item: "Join my Hide & Seek game through Game Center! Code: \(gameVM.game.shareCode)",
        label: {
          Label("Share", systemImage: "square.and.arrow.up")
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
      )
    }
    .padding(20)
    .frame(maxWidth: .infinity)
    .background(
      RoundedRectangle(cornerRadius: 24)
        .fill(Color(.secondarySystemGroupedBackground))
    )
  }

  private var rosterCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("Players", systemImage: "person.2.fill")
          .font(.system(size: 15, weight: .semibold, design: .rounded))
        Spacer()
        Text("\(gameVM.game.players.count)")
          .font(.system(size: 15, weight: .semibold, design: .rounded))
          .foregroundStyle(.secondary)
      }

      if gameVM.game.players.count == 1 {
        HStack(spacing: 12) {
          ProgressView()
          Text("Waiting for players to join…")
            .font(.system(size: 14, design: .rounded))
            .foregroundStyle(.secondary)
          Spacer()
        }
        .padding(.vertical, 8)
      }

      ForEach(gameVM.game.players) { player in
        Button {
          gameVM.toggleRole(for: player.id)
        } label: {
          HStack(spacing: 12) {
            PlayerBubbleView(
              player: player,
              size: 32,
              showName: false
            )
            .frame(width: 42, height: 42)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 6) {
                Text(player.name)
                  .font(.system(size: 15, weight: .medium, design: .rounded))
                if player.isHost {
                  Image(systemName: "crown.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.yellow)
                }
              }
              Text(player.role == .seeker ? "Seeker" : "Hider")
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(player.role == .seeker ? .blue : .secondary)
            }

            Spacer()

            Image(systemName: "arrow.triangle.2.circlepath")
              .font(.system(size: 13))
              .foregroundStyle(.tertiary)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(player.name), \(player.role.rawValue). Tap to change role.")
      }

      Button {
        gameVM.assignRolesRandomly(seekerCount: Int(seekerCount))
      } label: {
        Label("Shuffle Roles", systemImage: "shuffle")
          .font(.system(size: 14, weight: .semibold, design: .rounded))
          .frame(maxWidth: .infinity)
          .padding(.vertical, 10)
          .glassEffect(.regular.interactive(), in: .capsule)
      }
      .padding(.top, 4)
      .disabled(gameVM.game.players.count < 2)
    }
    .padding(20)
    .background(
      RoundedRectangle(cornerRadius: 24)
        .fill(Color(.secondarySystemGroupedBackground))
    )
  }

  private var settingsCard: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("Game Rules", systemImage: "slider.horizontal.3")
        .font(.system(size: 15, weight: .semibold, design: .rounded))

      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text("Seekers")
          Spacer()
          Text("\(Int(seekerCount))")
            .foregroundStyle(.secondary)
        }
        .font(.system(size: 14, design: .rounded))
        // Only show the slider when the range is valid (≥2 players means
        // there's at least one possible value above the minimum).
        if gameVM.game.players.count >= 3 {
          Slider(
            value: $seekerCount,
            in: 1...Double(gameVM.game.players.count - 1),
            step: 1,
            onEditingChanged: { editing in
              if !editing { gameVM.setSeekerCount(Int(seekerCount)) }
            }
          )
            .tint(.blue)
            .accessibilityLabel("Number of seekers")
            .accessibilityValue("\(Int(seekerCount))")
        } else {
          Text(
            gameVM.game.players.count < 2
              ? "Add players to configure seekers." : "With 2 players one is seeker, one is hider."
          )
          .font(.system(size: 12, design: .rounded))
          .foregroundStyle(.secondary)
        }
      }

      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text("Time Limit")
          Spacer()
          Text("\(Int(timeLimit / 60)) min")
            .foregroundStyle(.secondary)
        }
        .font(.system(size: 14, design: .rounded))
        Slider(
          value: $timeLimit,
          in: 120...7200,
          step: 60,
          onEditingChanged: { editing in
            if !editing { gameVM.updateTimeLimit(timeLimit) }
          }
        )
          .tint(.blue)
          .accessibilityLabel("Game time limit")
          .accessibilityValue("\(Int(timeLimit / 60)) minutes")
      }

      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text("Ping Every")
          Spacer()
          Text("\(Int(pingFrequency))s")
            .foregroundStyle(.secondary)
        }
        .font(.system(size: 14, design: .rounded))
        Slider(
          value: $pingFrequency,
          in: 5...60,
          step: 5,
          onEditingChanged: { editing in
            if !editing { gameVM.updatePingFrequency(pingFrequency) }
          }
        )
          .tint(.blue)
          .accessibilityLabel("Location ping frequency")
          .accessibilityValue("Every \(Int(pingFrequency)) seconds")
      }
    }
    .padding(20)
    .background(
      RoundedRectangle(cornerRadius: 24)
        .fill(Color(.secondarySystemGroupedBackground))
    )
  }

  private var boundaryCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("Play Area", systemImage: "map.fill")
        .font(.system(size: 15, weight: .semibold, design: .rounded))

      Text(
        !gameVM.game.boundary.isDefined
          ? "Define where you want to play. If you skip, a circle around your location is used."
          : "Boundary set — \(gameVM.game.boundary.coordinates.count) points, \(Int(gameVM.game.boundary.radius))m radius."
      )
      .font(.system(size: 13, design: .rounded))
      .foregroundStyle(.secondary)

      if let locationError = locationService.locationError {
        VStack(alignment: .leading, spacing: 8) {
          Label(locationError, systemImage: "location.slash.fill")
            .font(.system(.caption, design: .rounded, weight: .medium))
            .foregroundStyle(.orange)
          Button("Open Location Settings") {
            if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
              openURL(settingsURL)
            }
          }
          .font(.caption.weight(.semibold))
        }
      }

      HStack(spacing: 10) {
        Button {
          showBoundarySetup = true
        } label: {
          Label("Draw on Map", systemImage: "hand.draw")
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        Button {
          if !gameVM.useCircularBoundary() {
            showStartError = true
          }
        } label: {
          Label("Use Circle", systemImage: "circle.dashed")
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
      }
    }
    .padding(20)
    .background(
      RoundedRectangle(cornerRadius: 24)
        .fill(Color(.secondarySystemGroupedBackground))
    )
  }

  private var startButton: some View {
    VStack(spacing: 8) {
      Button {
        if !coordinator.startGame() {
          showStartError = true
        }
      } label: {
        HStack(spacing: 10) {
          Image(systemName: "play.fill")
          Text("Start Game")
        }
        .font(.system(size: 18, weight: .bold, design: .rounded))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .foregroundStyle(.white)
        .background(
          LinearGradient(
            colors: [.blue, .purple],
            startPoint: .leading,
            endPoint: .trailing
          )
        )
        .clipShape(Capsule())
        .shadow(color: .blue.opacity(0.3), radius: 12, y: 6)
      }
      .disabled(!gameVM.canStartGame)
      .opacity(gameVM.canStartGame ? 1 : 0.5)
      .accessibilityHint(gameVM.startReadinessMessage ?? "Starts the game for everyone.")

      if let message = gameVM.startReadinessMessage {
        Text(message)
          .font(.system(size: 12, design: .rounded))
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, 12)
      }
    }
  }

  private var leaveButton: some View {
    Button(role: .destructive) {
      showCancelConfirmation = true
    } label: {
      Text("Cancel Game")
        .font(.system(size: 15, weight: .medium, design: .rounded))
        .foregroundStyle(.red)
        .padding(.vertical, 8)
    }
  }
}
