import SwiftUI

struct FindView: View {
  @ObservedObject var gameVM: GameViewModel
  @State private var playerToMarkFound: Player?

  private let columns = [
    GridItem(.adaptive(minimum: 104, maximum: 144), spacing: 8)
  ]

  var body: some View {
    VStack(spacing: 0) {
      header

      if gameVM.allOtherPlayers.isEmpty {
        emptyState
      } else {
        playerGrid
      }

      GameMapView(
        center: gameVM.mapCenter,
        boundaryCoordinates: gameVM.boundaryCoordinates,
        players: gameVM.game.players,
        currentPlayerId: gameVM.currentPlayer.id,
        currentPlayerLocation: gameVM.currentPlayer.lastKnownLocation?.clCoordinate,
        currentPlayerRole: gameVM.currentPlayer.role,
        isCompact: true
      )
      .frame(maxHeight: 280)
      .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
      .padding(.horizontal, 16)
      .padding(.bottom, 8)
    }
    .background(Color(.systemGroupedBackground))
    .safeAreaInset(edge: .top, spacing: 0) {
      if gameVM.game.boundary.isDefined && !gameVM.isInsideBoundary {
        Label("Outside the play area", systemImage: "exclamationmark.triangle.fill")
          .font(.system(size: 13, weight: .semibold, design: .rounded))
          .foregroundStyle(.orange)
          .padding(.horizontal, 14)
          .padding(.vertical, 8)
          .background(.orange.opacity(0.12))
      }
    }
    .confirmationDialog(
      "Mark \(playerToMarkFound?.name ?? "this player") as found?",
      isPresented: Binding(
        get: { playerToMarkFound != nil },
        set: { if !$0 { playerToMarkFound = nil } }
      ),
      titleVisibility: .visible
    ) {
      if let player = playerToMarkFound {
        Button("Mark \(player.name) Found") {
          gameVM.markPlayerFound(player.id)
          playerToMarkFound = nil
        }
      }
      Button("Cancel", role: .cancel) { playerToMarkFound = nil }
    } message: {
      Text("Only confirm after you have physically found this hider.")
    }
  }

  // MARK: - Pieces

  private var header: some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        Text(gameVM.currentPlayer.role == .seeker ? "Seeking" : "Hiding")
          .font(.system(size: 28, weight: .bold, design: .rounded))
        Text(gameVM.gameTimeString)
          .font(.system(size: 15, weight: .medium, design: .rounded))
          .foregroundStyle(.secondary)
          .monospacedDigit()
      }
      Spacer()

      HStack(spacing: 4) {
        Image(systemName: gameVM.currentPlayer.role == .seeker ? "eye.fill" : "eye.slash.fill")
        Text(gameVM.currentPlayer.role.rawValue.capitalized)
      }
      .font(.system(size: 13, weight: .semibold, design: .rounded))
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .glassEffect(.regular, in: .capsule)
      .accessibilityLabel("You are a \(gameVM.currentPlayer.role.rawValue)")
    }
    .padding(.horizontal, 20)
    .padding(.top, 8)
    .padding(.bottom, 12)
  }

  private var playerGrid: some View {
    ScrollView {
      LazyVGrid(columns: columns, spacing: 4) {
        ForEach(gameVM.allOtherPlayers) { player in
          let isTarget = gameVM.isTarget(player)
          let canMarkFound =
            gameVM.currentPlayer.role == .seeker && player.role == .hider && !player.isFound
          if canMarkFound {
            Button {
              playerToMarkFound = player
            } label: {
              playerBubble(for: player, isTarget: isTarget)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playerAccessibilityLabel(player, isTarget: isTarget))
            .accessibilityHint("Marks this hider as found after confirmation")
          } else {
            playerBubble(for: player, isTarget: isTarget)
              .accessibilityLabel(playerAccessibilityLabel(player, isTarget: isTarget))
          }
        }
      }
      .padding(.horizontal, 16)
    }
    .frame(maxHeight: .infinity)
  }

  private func playerBubble(for player: Player, isTarget: Bool) -> some View {
    PlayerBubbleView(
      player: player,
      isTarget: isTarget,
      proximityTint: isTarget ? gameVM.proximityColor(for: player.id) : nil,
      proximityIntensity: isTarget ? gameVM.proximityIntensity(for: player.id) : 0,
      size: 80,
      showName: true
    )
    .overlay(alignment: .bottom) {
      if isTarget {
        let tint = gameVM.proximityColor(for: player.id)
        Text(gameVM.distanceString(for: player.id))
          .font(.system(size: 10, weight: .semibold, design: .rounded))
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(tint.opacity(0.18))
          .foregroundStyle(tint)
          .clipShape(Capsule())
          .offset(y: -4)
          .animation(.easeInOut(duration: 0.6), value: tint)
      }
    }
  }

  private func playerAccessibilityLabel(_ player: Player, isTarget: Bool) -> String {
    "\(player.name), \(player.role.rawValue)\(isTarget ? ", target at \(gameVM.distanceString(for: player.id))" : "")"
  }

  private var emptyState: some View {
    VStack(spacing: 16) {
      Spacer()
      Image(systemName: "person.2.slash")
        .font(.system(size: 48))
        .foregroundStyle(.secondary)
      Text("No other players")
        .font(.system(size: 17, weight: .semibold, design: .rounded))
      Text("Waiting for friends to join.")
        .font(.system(size: 14, design: .rounded))
        .foregroundStyle(.secondary)
      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
