import Combine
import Foundation
import SwiftUI
import UIKit

struct GameCenterAuthenticationRequest: Identifiable {
    let id = UUID()
    let viewController: UIViewController
}

/// Owns the active room and keeps it recoverable across view changes,
/// connectivity interruptions, and ordinary app relaunches.
@MainActor
final class AppCoordinator: ObservableObject {
    enum Phase: Equatable {
        case welcome
        case hostingLobby
        case enteringCode
        case joiningLobby
        case inGame
    }

    @Published var phase: Phase = .welcome
    @Published var displayName = ""
    @Published var gameVM: GameViewModel?
    @Published var chatVM: ChatViewModel?
    @Published var connectionError: String?
    @Published private(set) var recoverableSession: RecoverableSession?
    @Published var authenticationRequest: GameCenterAuthenticationRequest?

    private let nameKey = "com.hideandseek.displayName"
    private let playerIDKey = "com.hideandseek.playerID"
    private var persistentPlayerID: UUID
    private var transport: GameKitService?
    private var cancellables = Set<AnyCancellable>()
    private var persistenceCancellable: AnyCancellable?

    init() {
        let defaults = UserDefaults.standard
        let storedName = defaults.string(forKey: nameKey) ?? ""
        let sanitizedName = PlayerName.sanitized(storedName, fallback: "")

        if let stored = defaults.string(forKey: playerIDKey), let id = UUID(uuidString: stored) {
            persistentPlayerID = id
        } else {
            let id = UUID()
            persistentPlayerID = id
            defaults.set(id.uuidString, forKey: playerIDKey)
        }

        displayName = sanitizedName
        if sanitizedName != storedName {
            defaults.set(sanitizedName, forKey: nameKey)
        }

        recoverableSession = SessionRecoveryStore.load()
        if displayName.isEmpty, let recoveredName = recoverableSession?.currentPlayer.name {
            displayName = PlayerName.sanitized(recoveredName, fallback: "")
            defaults.set(displayName, forKey: nameKey)
        }
    }

    // MARK: - Welcome actions

    func saveName(_ name: String) {
        let sanitized = PlayerName.sanitized(name, fallback: "")
        guard !sanitized.isEmpty else { return }
        displayName = sanitized
        UserDefaults.standard.set(sanitized, forKey: nameKey)
    }

    func startHosting() {
        guard !displayName.isEmpty else { return }
        beginFreshSession(isHost: true)
        phase = .hostingLobby
        gameVM?.startHostingLobby()
    }

    /// Opens the code-entry screen without starting matchmaking. This avoids
    /// an unnecessary Game Center request until the player has a complete code.
    func prepareToJoin() {
        guard !displayName.isEmpty else { return }
        beginFreshSession(isHost: false)
        phase = .enteringCode
    }

    func joinGame(code: String) {
        guard let code = Game.normalizedShareCode(code), let gameVM else {
            connectionError = "Enter the complete six-character game code."
            return
        }
        connectionError = nil
        phase = .joiningLobby
        gameVM.joinGame(code: code)
    }

    func resumeLastGame() {
        guard let session = recoverableSession, session.isStillUseful else {
            discardRecoverableGame()
            return
        }

        connectionError = nil
        persistentPlayerID = session.currentPlayer.id
        UserDefaults.standard.set(session.currentPlayer.id.uuidString, forKey: playerIDKey)
        if displayName.isEmpty {
            saveName(session.currentPlayer.name)
        }

        let shouldHost = session.game.hostId == session.currentPlayer.id
        installSession(
            displayName: session.currentPlayer.name,
            isHost: shouldHost,
            playerID: session.currentPlayer.id,
            restoredGame: session.game,
            restoredPlayer: session.currentPlayer,
            messages: session.messages
        )
        recoverableSession = nil

        switch session.game.state {
        case .lobby:
            phase = shouldHost ? .hostingLobby : .joiningLobby
        case .playing:
            phase = .inGame
        case .finished:
            phase = .inGame
        }

        if shouldHost {
            gameVM?.startHostingLobby()
        } else {
            gameVM?.joinGame(code: session.game.shareCode)
        }
    }

    func discardRecoverableGame() {
        SessionRecoveryStore.clear()
        recoverableSession = nil
    }

    // MARK: - Lobby and lifecycle

    @discardableResult
    func startGame() -> Bool {
        guard gameVM?.startGame() == true else { return false }
        phase = .inGame
        return true
    }

    func scenePhaseChanged(_ scenePhase: ScenePhase) {
        switch scenePhase {
        case .active:
            gameVM?.applicationDidBecomeActive()
        case .inactive, .background:
            persistCurrentSession()
        @unknown default:
            persistCurrentSession()
        }
    }

    /// Intentionally leaves the room. Transient network failures never call
    /// this path, so their roster, chat, and last-known positions remain intact.
    func leave() {
        if gameVM?.hasUndeliveredFinalResult == true {
            connectionError = "Waiting to deliver the final result to every player. You can close the app; delivery will resume next time."
            return
        }
        gameVM?.teardown()
        persistenceCancellable?.cancel()
        persistenceCancellable = nil
        cancellables.removeAll()
        transport = nil
        gameVM = nil
        chatVM = nil
        authenticationRequest = nil
        phase = .welcome
        SessionRecoveryStore.clear()
        recoverableSession = nil
    }

    // MARK: - Session construction

    private func beginFreshSession(isHost: Bool) {
        connectionError = nil
        discardRecoverableGame()
        installSession(
            displayName: displayName,
            isHost: isHost,
            playerID: persistentPlayerID,
            restoredGame: nil,
            restoredPlayer: nil,
            messages: []
        )
    }

    private func installSession(
        displayName: String,
        isHost: Bool,
        playerID: UUID,
        restoredGame: Game?,
        restoredPlayer: Player?,
        messages: [Message]
    ) {
        gameVM?.teardown()
        cancellables.removeAll()
        persistenceCancellable?.cancel()

        let transport = GameKitService()
        let gameVM = GameViewModel(
            displayName: displayName,
            transport: transport,
            isHost: isHost,
            playerID: playerID,
            restoredGame: restoredGame,
            restoredPlayer: restoredPlayer
        )
        let chatVM = ChatViewModel(initialMessages: messages)
        chatVM.bind(to: gameVM)

        self.transport = transport
        self.gameVM = gameVM
        self.chatVM = chatVM
        wire(gameVM: gameVM, chatVM: chatVM, transport: transport)
        persistCurrentSession()
    }

    private func wire(
        gameVM: GameViewModel,
        chatVM: ChatViewModel,
        transport: GameKitService
    ) {
        gameVM.onGameStarted
            .sink { [weak self] in self?.phase = .inGame }
            .store(in: &cancellables)

        gameVM.onLeftGame
            .sink { [weak self, weak gameVM] in
                guard let self else { return }
                if let reason = gameVM?.exitReason {
                    self.connectionError = reason
                }
                self.leave()
            }
            .store(in: &cancellables)

        transport.authenticationViewController
            .receive(on: RunLoop.main)
            .sink { [weak self] viewController in
                guard let self else { return }
                if let viewController {
                    if self.authenticationRequest?.viewController !== viewController {
                        self.authenticationRequest = GameCenterAuthenticationRequest(
                            viewController: viewController
                        )
                    }
                } else {
                    self.authenticationRequest = nil
                }
            }
            .store(in: &cancellables)

        persistenceCancellable = gameVM.$game
            .combineLatest(gameVM.$currentPlayer, chatVM.$messages)
            .throttle(for: .seconds(2), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] values in
                guard let self else { return }
                let (game, player, messages) = values
                guard self.phase != .welcome, self.phase != .enteringCode else { return }
                if game.state != .finished {
                    SessionRecoveryStore.save(
                        game: game,
                        currentPlayer: player,
                        messages: messages
                    )
                }
            }

        // A client deletes terminal state immediately after acknowledging it.
        // A host instead persists a short-lived tombstone until every remaining
        // player acknowledges the result, so a process death cannot erase an
        // offline participant's final state.
        gameVM.$game
            .sink { [weak self, weak gameVM, weak chatVM] game in
                guard game.state == .finished,
                      let self, let gameVM, let chatVM else { return }
                if game.needsTerminalRecovery(for: gameVM.currentPlayer.id) {
                    SessionRecoveryStore.save(
                        game: game,
                        currentPlayer: gameVM.currentPlayer,
                        messages: chatVM.messages
                    )
                } else {
                    SessionRecoveryStore.clear()
                    self.recoverableSession = nil
                }
            }
            .store(in: &cancellables)
    }

    private func persistCurrentSession() {
        guard phase != .welcome, phase != .enteringCode,
              let gameVM, let chatVM else { return }
        SessionRecoveryStore.save(
            game: gameVM.game,
            currentPlayer: gameVM.currentPlayer,
            messages: chatVM.messages
        )
    }
}
