import SwiftUI

struct SettingsView: View {
  @ObservedObject var coordinator: AppCoordinator
  @ObservedObject var gameVM: GameViewModel
  @ObservedObject var chatVM: ChatViewModel

  @State private var showLeaveConfirm = false
  @State private var showEndConfirm = false
  @State private var showKickAlert = false
  @State private var playerToKick: Player?
  @State private var pingFrequency: Double
  @State private var soundsEnabled: Bool

  init(coordinator: AppCoordinator, gameVM: GameViewModel, chatVM: ChatViewModel) {
    self.coordinator = coordinator
    self.gameVM = gameVM
    self.chatVM = chatVM
    self._pingFrequency = State(initialValue: gameVM.game.pingFrequency)
    self._soundsEnabled = State(initialValue: SoundService.shared.soundsEnabled)
  }

  var body: some View {
    NavigationStack {
      List {
        gameInfoSection

        if gameVM.isHost {
          hostControlsSection
          if !gameVM.moderationReports.isEmpty {
            safetyReportsSection
          }
          if !gameVM.allOtherPlayers.isEmpty {
            playerManagementSection
          }
        }

        if !blockedPlayers.isEmpty {
          blockedPlayersSection
        }

        preferencesSection
        privacySection
        actionsSection
      }
      .navigationTitle("Settings")
      .navigationBarTitleDisplayMode(.large)
      .alert("Leave Game?", isPresented: $showLeaveConfirm) {
        Button("Cancel", role: .cancel) {}
        Button("Leave", role: .destructive) {
          coordinator.leave()
        }
      } message: {
        Text("You'll be returned to the start screen.")
      }
      .alert("End Game?", isPresented: $showEndConfirm) {
        Button("Cancel", role: .cancel) {}
        Button("End Game", role: .destructive) {
          gameVM.endGame(reason: "Host ended the game")
        }
      } message: {
        Text("This ends the game for everyone.")
      }
      .alert("Kick Player?", isPresented: $showKickAlert) {
        Button("Cancel", role: .cancel) {}
        Button("Kick", role: .destructive) {
          if let player = playerToKick {
            gameVM.kickPlayer(player.id)
          }
        }
      } message: {
        if let player = playerToKick {
          Text("Remove \(player.name) from the game?")
        }
      }
      .onChange(of: gameVM.game.pingFrequency) { _, newValue in
        if pingFrequency != newValue {
          pingFrequency = newValue
        }
      }
    }
  }

  // MARK: - Sections

  private var gameInfoSection: some View {
    Section {
      HStack {
        Label("Game Code", systemImage: "qrcode")
        Spacer()
        Text(gameVM.game.shareCode)
          .font(.system(.body, design: .monospaced))
          .foregroundStyle(.secondary)
      }
      HStack {
        Label("Time Remaining", systemImage: "clock")
        Spacer()
        Text(gameVM.gameTimeString)
          .foregroundStyle(.secondary)
          .monospacedDigit()
      }
      HStack {
        Label("Players", systemImage: "person.2")
        Spacer()
        Text("\(gameVM.game.players.count)")
          .foregroundStyle(.secondary)
      }
      HStack {
        Label {
          Text("Status")
        } icon: {
          Image(systemName: "circle.fill")
            .foregroundStyle(gameVM.game.state == .playing ? .green : .orange)
        }
        Spacer()
        Text(gameVM.game.state.rawValue.capitalized)
          .foregroundStyle(.secondary)
      }
      HStack {
        Label(
          "You are",
          systemImage: gameVM.currentPlayer.role == .seeker ? "eye.fill" : "eye.slash.fill")
        Spacer()
        Text(gameVM.currentPlayer.role.rawValue.capitalized)
          .foregroundStyle(gameVM.currentPlayer.role == .seeker ? .blue : .secondary)
      }
    } header: {
      Text("Game Info")
    } footer: {
      Text(
        "Locations and chat may show last-known information during an interruption. Hide & Seek is a game, not an emergency or personal-safety service."
      )
    }
  }

  private var hostControlsSection: some View {
    Section {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Label("Ping Frequency", systemImage: "antenna.radiowaves.left.and.right")
          Spacer()
          Text("\(Int(pingFrequency))s")
            .foregroundStyle(.secondary)
        }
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
      VStack(alignment: .leading, spacing: 10) {
        Label("Add Time", systemImage: "plus.circle")
        HStack(spacing: 8) {
          ForEach([60, 300, 600], id: \.self) { seconds in
            Button {
              gameVM.addTime(TimeInterval(seconds))
              HapticsService.shared.pingTap()
            } label: {
              Text("+\(seconds / 60)m")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(.blue.opacity(0.12))
                .foregroundStyle(.blue)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
          }
        }
      }
    } header: {
      Text("Host Controls")
    }
  }

  private var playerManagementSection: some View {
    Section {
      ForEach(gameVM.allOtherPlayers) { player in
        HStack {
          PlayerBubbleView(player: player, size: 32, showName: false)
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text(player.name)
              .font(.system(size: 15, weight: .medium, design: .rounded))
            Text(player.role.rawValue.capitalized)
              .font(.system(size: 12, design: .rounded))
              .foregroundStyle(.secondary)
          }
          Spacer()
          if player.isFound {
            Image(systemName: "checkmark.circle.fill")
              .foregroundStyle(.green)
          }
          Button {
            playerToKick = player
            showKickAlert = true
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.red.opacity(0.7))
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Kick \(player.name)")
        }
      }
    } header: {
      Text("Players")
    }
  }

  private var safetyReportsSection: some View {
    Section {
      ForEach(gameVM.moderationReports) { report in
        VStack(alignment: .leading, spacing: 8) {
          Text("Report about \(playerName(report.reportedPlayerId))")
            .font(.headline)
          Text("From \(playerName(report.reporterId))")
            .font(.caption)
            .foregroundStyle(.secondary)
          if !report.excerpt.isEmpty {
            Text("“\(report.excerpt)”")
              .font(.subheadline)
              .lineLimit(3)
          }
          HStack {
            Button("Dismiss") {
              gameVM.dismissReport(report.id)
            }
            .buttonStyle(.bordered)
            Spacer()
            if report.reportedPlayerId != gameVM.currentPlayer.id {
              Button("Remove Player", role: .destructive) {
                gameVM.kickPlayer(report.reportedPlayerId)
              }
              .buttonStyle(.borderedProminent)
            }
          }
        }
        .padding(.vertical, 4)
      }
    } header: {
      Text("Safety Reports")
    } footer: {
      Text("Review reports promptly. Removing a player persists for this recoverable game.")
    }
  }

  private var blockedPlayers: [Player] {
    gameVM.game.players.filter { chatVM.isBlocked($0.id) }
  }

  private var blockedPlayersSection: some View {
    Section("Blocked Chat") {
      ForEach(blockedPlayers) { player in
        HStack {
          Text(player.name)
          Spacer()
          Button("Unblock") {
            chatVM.unblockPlayer(player.id)
          }
          .buttonStyle(.bordered)
        }
      }
    }
  }

  private func playerName(_ id: UUID) -> String {
    gameVM.game.players.first(where: { $0.id == id })?.name ?? "Former player"
  }

  private var preferencesSection: some View {
    Section {
      Toggle(isOn: $soundsEnabled) {
        Label("Sounds", systemImage: "speaker.wave.2")
      }
      .onChange(of: soundsEnabled) { _, newValue in
        SoundService.shared.soundsEnabled = newValue
      }
    } header: {
      Text("Preferences")
    }
  }

  private var privacySection: some View {
    Section {
      NavigationLink {
        PrivacySafetyView()
      } label: {
        Label("Privacy & Safety", systemImage: "hand.raised.fill")
      }
    }
  }

  private var actionsSection: some View {
    Section {
      if gameVM.isHost {
        Button {
          showEndConfirm = true
        } label: {
          Label("End Game", systemImage: "stop.circle.fill")
            .foregroundStyle(.red)
        }
      } else {
        Button {
          showLeaveConfirm = true
        } label: {
          Label("Leave Game", systemImage: "rectangle.portrait.and.arrow.right")
            .foregroundStyle(.red)
        }
      }
    }
  }
}

/// Plain-language disclosure kept inside the app so players can review what
/// leaves their device before or during a game.
struct PrivacySafetyView: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    List {
      Section("Location") {
        Text(
          "During a game, your precise location is sent through Game Center to the current game host. The host uses it to enforce the play area and sends other players privacy-preserving distance readings. Active opponents do not receive your coordinates."
        )
        Text(
          "If you grant Always access, sharing can continue during an active game while the app is in the background. Location updates stop when you intentionally leave or the game ends."
        )
      }

      Section("Identity & Chat") {
        Text(
          "Your display name, an app-generated player identifier, game state, and chat messages are shared only with the players needed to run the private room reached with its shared code. Game Center account and transport security are provided by Apple."
        )
        Text(
          "Team chat is relayed only to the intended team. Chat is disabled when Game Center reports that personalized communication is restricted. Severe abusive language is rejected by the host. You can press and hold another player's message to report and block them; reports go to the current room host for action. The app has no advertising or cross-app tracking."
        )
      }

      Section("Recovery on This Device") {
        Text(
          "To recover from a dropped connection or relaunch, the app stores the current game, last-known player locations, and up to 200 recent messages in its protected local container. It excludes that data from backups and deletes it when you leave, when the game ends, or after the recovery window expires."
        )
      }

      Section("Play Safely") {
        Text(
          "Connection indicators, maps, chat, and distances may show last-known information during an interruption. Hide & Seek is not an emergency, navigation, or personal-safety service. Play in a permitted area, stay aware of traffic and hazards, and keep another way to contact your group."
        )
      }
    }
    .navigationTitle("Privacy & Safety")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button("Done") { dismiss() }
      }
    }
  }
}
