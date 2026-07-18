import SwiftUI
import UIKit

/// In-game tab bar. Driven by shared VMs owned by the AppCoordinator, so
/// state survives tab switches and the coordinator can tear everything
/// down in one place on leave.
struct ContentView: View {
  @ObservedObject var coordinator: AppCoordinator
  @ObservedObject var gameVM: GameViewModel
  @ObservedObject var chatVM: ChatViewModel
  @State private var selectedTab = 0

  var body: some View {
    TabView(selection: $selectedTab) {
      FindView(gameVM: gameVM)
        .tabItem {
          Image(systemName: "dot.viewfinder")
          Text("Find")
        }
        .tag(0)

      FullMapView(gameVM: gameVM)
        .tabItem {
          Image(systemName: "map.fill")
          Text("Map")
        }
        .tag(1)

      ChatView(chatVM: chatVM, gameVM: gameVM)
        .tabItem {
          Image(systemName: "bubble.left.and.bubble.right.fill")
          Text("Chat")
        }
        .tag(2)

      SettingsView(coordinator: coordinator, gameVM: gameVM, chatVM: chatVM)
        .tabItem {
          Image(systemName: "gearshape.fill")
          Text("Settings")
        }
        .tag(3)
    }
    .tint(.blue)
    .safeAreaInset(edge: .top, spacing: 0) {
      ConnectionStatusBanner(
        state: gameVM.connectionState,
        status: gameVM.connectionStatus,
        queuedCount: gameVM.queuedReliableMessageCount,
        onRetry: gameVM.retryConnection
      )
      .padding(.horizontal, 12)
      .padding(.top, 6)
    }
    .disabled(gameVM.showGameOver)
    .accessibilityHidden(gameVM.showGameOver)
    .overlay {
      if gameVM.showGameOver {
        GameOverView(gameVM: gameVM) {
          coordinator.leave()
        }
      }
    }
    .onAppear {
      UIApplication.shared.isIdleTimerDisabled = true
    }
    .onDisappear {
      UIApplication.shared.isIdleTimerDisabled = false
    }
  }
}

/// A non-blocking status surface used in lobbies and active games. The game
/// remains visible while Game Center reconnects, and players can request an
/// immediate retry without losing their local state.
struct ConnectionStatusBanner: View {
  let state: TransportConnectionState
  let status: String?
  let queuedCount: Int
  let onRetry: () -> Void

  private var shouldShow: Bool {
    state != .connected || queuedCount > 0 || status != nil
  }

  private var isBusy: Bool {
    switch state {
    case .authenticating, .matchmaking, .reconnecting:
      return true
    default:
      return false
    }
  }

  private var canRetry: Bool {
    switch state {
    case .idle, .awaitingAuthentication, .reconnecting, .failed:
      return true
    default:
      return false
    }
  }

  private var tint: Color {
    switch state {
    case .connected: return .green
    case .failed: return .red
    case .idle, .awaitingAuthentication: return .orange
    default: return .blue
    }
  }

  private var icon: String {
    switch state {
    case .connected: return "checkmark.icloud.fill"
    case .failed: return "exclamationmark.icloud.fill"
    case .idle, .awaitingAuthentication: return "person.crop.circle.badge.exclamationmark"
    default: return "arrow.triangle.2.circlepath.icloud.fill"
    }
  }

  private var title: String {
    switch state {
    case .idle:
      return "Game connection paused"
    case .authenticating:
      return "Signing in to Game Center"
    case .awaitingAuthentication:
      return "Game Center sign-in needed"
    case .matchmaking(let attempt):
      return attempt > 1 ? "Finding your game · attempt \(attempt)" : "Finding your game"
    case .connected:
      return queuedCount > 0
        ? "Sending \(queuedCount) queued update\(queuedCount == 1 ? "" : "s")" : "Connected"
    case .reconnecting(let attempt):
      return "Reconnecting · attempt \(attempt)"
    case .failed:
      return "Connection needs attention"
    }
  }

  private var detail: String {
    if let status, !status.isEmpty {
      return status
    }
    switch state {
    case .idle:
      return "Your game stays open. Retry when you have Wi-Fi or cellular service."
    case .authenticating:
      return "Keep this screen open while Game Center verifies your account."
    case .awaitingAuthentication:
      return "Complete the Game Center prompt to continue."
    case .matchmaking:
      return "Securely matching this game code to the other players."
    case .connected:
      return queuedCount > 0 ? "Updates saved during the interruption are being delivered." : ""
    case .reconnecting:
      return "Your game remains open and queued updates will send automatically."
    case .failed(let message):
      return message
    }
  }

  var body: some View {
    if shouldShow {
      HStack(spacing: 12) {
        if isBusy {
          ProgressView()
            .tint(tint)
            .accessibilityHidden(true)
        } else {
          Image(systemName: icon)
            .foregroundStyle(tint)
            .accessibilityHidden(true)
        }

        VStack(alignment: .leading, spacing: 2) {
          Text(title)
            .font(.system(.subheadline, design: .rounded, weight: .semibold))
          if !detail.isEmpty {
            Text(detail)
              .font(.system(.caption, design: .rounded))
              .foregroundStyle(.secondary)
              .lineLimit(3)
          }
        }

        Spacer(minLength: 4)

        if canRetry {
          Button("Retry", action: onRetry)
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            .tint(tint)
            .accessibilityHint("Retries the Game Center connection without leaving the game")
        }
      }
      .padding(12)
      .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
      .overlay {
        RoundedRectangle(cornerRadius: 16)
          .stroke(tint.opacity(0.25), lineWidth: 1)
      }
      .transition(.move(edge: .top).combined(with: .opacity))
    }
  }
}

/// Game-over overlay. Shown once the host ends the game or time runs
/// out. Tapping Done returns to the welcome screen.
struct GameOverView: View {
  @ObservedObject var gameVM: GameViewModel
  let onDone: () -> Void

  var body: some View {
    ZStack {
      Color.black.opacity(0.6).ignoresSafeArea()

      GeometryReader { geometry in
        ScrollView {
          VStack(spacing: 20) {
            Image(systemName: "flag.checkered")
              .font(.system(size: 50))
              .foregroundStyle(.white)
              .accessibilityHidden(true)

            Text("Game Over")
              .font(.system(.largeTitle, design: .rounded, weight: .bold))
              .foregroundStyle(.white)

            Text(gameVM.gameOverMessage)
              .font(.system(.body, design: .rounded))
              .foregroundStyle(.white.opacity(0.85))
              .multilineTextAlignment(.center)
              .padding(.horizontal, 30)

            VStack(spacing: 8) {
              ForEach(gameVM.game.players.filter { $0.role == .hider }) { player in
                HStack {
                  Text(player.name)
                    .foregroundStyle(.white)
                  Spacer()
                  if player.isFound {
                    Label("Found", systemImage: "eye.fill")
                      .foregroundStyle(.red)
                  } else {
                    Label("Stayed hidden", systemImage: "checkmark.seal.fill")
                      .foregroundStyle(.green)
                  }
                }
                .font(.system(.subheadline, design: .rounded, weight: .medium))
              }
              if gameVM.game.players.filter({ $0.role == .hider }).isEmpty {
                Text("No hiders this round.")
                  .font(.system(.subheadline, design: .rounded))
                  .foregroundStyle(.white.opacity(0.7))
              }
            }
            .padding()
            .frame(maxWidth: 520)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 24)

            if gameVM.hasUndeliveredFinalResult {
              VStack(spacing: 8) {
                ProgressView()
                  .tint(.white)
                Text(gameVM.isFinalizingFinalResult
                  ? "Finalizing reliable delivery…"
                  : (gameVM.isAwaitingFinalConfirmation
                    ? "Confirming the final result with the host…"
                    : "Delivering the final result to \(gameVM.pendingFinalResultCount) player\(gameVM.pendingFinalResultCount == 1 ? "" : "s")…"))
                  .font(.system(.subheadline, design: .rounded, weight: .semibold))
                  .foregroundStyle(.white)
                  .multilineTextAlignment(.center)
                Text(gameVM.isFinalizingFinalResult
                  ? "This takes only a moment and prevents an exit from clearing the last confirmation in flight."
                  : (gameVM.isAwaitingFinalConfirmation
                    ? "Keep this game open for a moment. If the connection drops, confirmation resumes when you reopen it."
                    : "If someone is offline, you can close the app. Delivery resumes when you reopen this game."))
                  .font(.system(.caption, design: .rounded))
                  .foregroundStyle(.white.opacity(0.75))
                  .multilineTextAlignment(.center)
              }
              .padding(.horizontal, 30)
            }

            Button(action: onDone) {
              Text(gameVM.hasUndeliveredFinalResult
                ? (gameVM.isFinalizingFinalResult
                  ? "Finalizing…"
                  : (gameVM.isAwaitingFinalConfirmation ? "Confirming…" : "Waiting for Players…"))
                : "Done")
                .font(.system(.body, design: .rounded, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 40)
                .padding(.vertical, 12)
                .background(.blue)
                .clipShape(Capsule())
            }
            .disabled(gameVM.hasUndeliveredFinalResult)
            .opacity(gameVM.hasUndeliveredFinalResult ? 0.55 : 1)
          }
          .frame(maxWidth: .infinity, minHeight: geometry.size.height)
          .padding(.vertical, 30)
        }
      }
    }
    .transition(.opacity)
    .accessibilityElement(children: .contain)
  }
}
