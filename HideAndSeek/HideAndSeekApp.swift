import SwiftUI
import UIKit

@main
struct HideAndSeekApp: App {
    @StateObject private var coordinator = AppCoordinator()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView(coordinator: coordinator)
                .preferredColorScheme(.none) // follow system
                .onChange(of: scenePhase) { _, newPhase in
                    coordinator.scenePhaseChanged(newPhase)
                }
        }
    }
}

/// Top-level router. Swaps the entire screen based on app phase so each
/// scene gets clean lifecycle.
struct RootView: View {
    @ObservedObject var coordinator: AppCoordinator

    var body: some View {
        Group {
            switch coordinator.phase {
            case .welcome:
                WelcomeView(coordinator: coordinator)
                    .transition(.opacity)

            case .hostingLobby:
                if let vm = coordinator.gameVM {
                    HostLobbyView(coordinator: coordinator, gameVM: vm)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    WelcomeView(coordinator: coordinator)
                }

            case .enteringCode, .joiningLobby:
                if let vm = coordinator.gameVM {
                    JoinLobbyView(coordinator: coordinator, gameVM: vm)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    WelcomeView(coordinator: coordinator)
                }

            case .inGame:
                if let gameVM = coordinator.gameVM, let chatVM = coordinator.chatVM {
                    ContentView(
                        coordinator: coordinator,
                        gameVM: gameVM,
                        chatVM: chatVM
                    )
                    .transition(.opacity)
                } else {
                    WelcomeView(coordinator: coordinator)
                }
            }
        }
        .animation(.easeInOut(duration: 0.3), value: coordinator.phase)
        .fullScreenCover(item: $coordinator.authenticationRequest) { request in
            GameCenterAuthenticationView(viewController: request.viewController)
                .ignoresSafeArea()
                .interactiveDismissDisabled()
        }
    }
}

/// Hosts the authentication controller supplied by GameKit. GameKit owns its
/// dismissal lifecycle; the coordinator clears the cover when authentication
/// succeeds or fails.
private struct GameCenterAuthenticationView: UIViewControllerRepresentable {
    let viewController: UIViewController

    func makeUIViewController(context: Context) -> UIViewController {
        viewController
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}
