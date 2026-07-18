import Combine
import CoreLocation
import Foundation
import SwiftUI

/// Authoritative game state and transport-neutral realtime synchronization.
///
/// The current host owns mutations. Clients keep a redacted snapshot, send
/// commands only to the authenticated host peer, and retain their state through
/// transient disconnects. Every snapshot carries `(hostEpoch, revision)` so
/// delayed packets from an old connection or host cannot roll state backward.
@MainActor
final class GameViewModel: ObservableObject {
    // MARK: UI state

    @Published var game: Game
    @Published var currentPlayer: Player
    @Published private(set) var isHost: Bool
    @Published var playerDistances: [UUID: Double] = [:]
    @Published var boundaryPoints: [CLLocationCoordinate2D] = []
    @Published var isSettingBoundary = false
    @Published var showGameOver = false
    @Published var gameOverMessage = ""
    @Published var peerConnectionCount = 0
    @Published var connectionStatus: String?
    @Published private(set) var connectionState: TransportConnectionState = .idle
    @Published private(set) var queuedReliableMessageCount = 0
    @Published private(set) var allowsPersonalizedCommunication = true
    @Published private(set) var startError: String?
    @Published private(set) var isInsideBoundary = true
    @Published private(set) var hasUsableLocation = false
    @Published private(set) var moderationReports: [PlayerReport] = []
    @Published private(set) var isFinalizingFinalResult = false

    var pendingFinalResultCount: Int {
        isHost ? game.pendingTerminalPlayerIds.count : 0
    }

    var hasUndeliveredFinalResult: Bool {
        guard game.state == .finished else { return false }
        return isHost
            ? (!game.pendingTerminalPlayerIds.isEmpty || isFinalizingFinalResult)
            : !game.terminalAcknowledgedPlayerIds.contains(currentPlayer.id)
    }

    var isAwaitingFinalConfirmation: Bool {
        game.state == .finished && !isHost && hasUndeliveredFinalResult
    }

    private(set) var exitReason: String?

    let onGameStarted = PassthroughSubject<Void, Never>()
    let onLeftGame = PassthroughSubject<Void, Never>()
    /// ChatViewModel consumes only these validated events, never raw transport.
    let validatedChat = PassthroughSubject<Message, Never>()
    let validatedChatHistory = PassthroughSubject<[Message], Never>()

    // MARK: Dependencies and session state

    private let transport: any RealtimeTransport
    private let locationService = LocationService.shared
    private let hapticsService = HapticsService.shared
    private let soundService = SoundService.shared

    private var pingTimer: Timer?
    private var gameTimer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var hostElectionTask: Task<Void, Never>?
    private var recoveryProbeTask: Task<Void, Never>?
    private var authorityReconciliationTask: Task<Void, Never>?
    private var terminalFinalizationTask: Task<Void, Never>?
    private var expectedElectionHostId: UUID?
    private var cachedBoundaryRadius: Double?
    private var isTearingDown = false
    private var connectionIntentStarted = false
    private var hasReceivedAuthoritativeSnapshot = false
    private var experiencedConnectionInterruption = false
    private var needsMigrationProbe = false
    private var isProbingForMigratedHost = false
    private var lastAppliedProximityRevision: UInt64 = 0

    /// Transport identities are stable strings. Keep the last host peer through
    /// a disconnect so reliable targeted commands can remain in the outbox.
    private var peerIdToPlayerId: [String: UUID] = [:]
    private var playerIdToPeer: [UUID: TransportPeer] = [:]
    private var hostPeer: TransportPeer?
    private var bannedPlayerIDs = Set<UUID>()

    private var lastLocationSentAt: Date?
    private var lastLocationSent: CLLocation?
    private var pendingAuthorityMessages: [NetworkMessage] = []
    private var localAllowsPersonalizedCommunication = true
    private var countdownAnchor: (remaining: TimeInterval, uptime: TimeInterval)?
    private var lastTerminalAckSentAt: Date?

    private static let maximumChatHistory = 200
    private var chatHistory: [Message] = []
    private var nextChatSequence: UInt64 = 1

    init(
        displayName: String,
        transport: any RealtimeTransport,
        isHost: Bool,
        playerID: UUID = UUID(),
        restoredGame: Game? = nil,
        restoredPlayer: Player? = nil
    ) {
        var player = restoredPlayer ?? Player(
            id: playerID,
            name: displayName,
            role: isHost ? .seeker : .hider,
            isHost: isHost
        )
        player.name = PlayerName.sanitized(displayName)
        player.isHost = isHost
        player.isConnected = true
        player.lastSeen = Date()

        var initialGame = restoredGame ?? Game(hostId: player.id)
        if isHost {
            initialGame.hostId = player.id
        }
        for index in initialGame.players.indices {
            initialGame.players[index].isHost = initialGame.players[index].id == initialGame.hostId
        }
        if let index = initialGame.players.firstIndex(where: { $0.id == player.id }) {
            var restored = initialGame.players[index]
            restored.name = player.name
            restored.isHost = isHost
            restored.isConnected = true
            restored.lastSeen = Date()
            if let local = player.lastKnownLocation {
                restored.lastKnownLocation = local
                restored.locationUpdatedAt = player.locationUpdatedAt
            }
            player = restored
            initialGame.players[index] = restored
        } else {
            initialGame.players.append(player)
        }

        self.transport = transport
        self.isHost = isHost
        self.currentPlayer = player
        self.game = initialGame
        self.cachedBoundaryRadius = initialGame.boundary.radius
        self.hasReceivedAuthoritativeSnapshot = isHost
        self.needsMigrationProbe = restoredGame?.state == .playing && isHost
        self.bannedPlayerIDs = Set(initialGame.blockedPlayerIds)

        wireLocation()
        wireNetwork()
        locationService.requestPermission()
        if initialGame.state == .playing {
            let wallRemaining = initialGame.endsAt?.timeIntervalSinceNow ?? initialGame.timeRemaining
            setCountdownAnchor(min(initialGame.timeRemaining, max(0, wallRemaining)))
        }
        refreshTimeRemaining()
        if initialGame.state == .playing {
            locationService.beginGameplayUpdates()
            startLocalTimers()
        } else if initialGame.state == .finished {
            applyFinishedState(reason: initialGame.endReason ?? "Game over", notify: false)
        }
    }

    deinit {
        pingTimer?.invalidate()
        gameTimer?.invalidate()
        hostElectionTask?.cancel()
        recoveryProbeTask?.cancel()
        authorityReconciliationTask?.cancel()
        terminalFinalizationTask?.cancel()
    }

    // MARK: Connection lifecycle

    func startHostingLobby() {
        connectionIntentStarted = true
        if needsMigrationProbe {
            // After a process death, surviving players may already have elected
            // a new authority. Probe as a joiner first; if no migrated room is
            // found, fall back to reopening the original host role.
            needsMigrationProbe = false
            isProbingForMigratedHost = true
            isHost = false
            currentPlayer.isHost = false
            transport.connect(
                shareCode: game.shareCode,
                displayName: currentPlayer.name,
                role: .joiner
            )
            recoveryProbeTask?.cancel()
            recoveryProbeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                guard !Task.isCancelled, let self, self.isProbingForMigratedHost else { return }
                self.isProbingForMigratedHost = false
                self.isHost = true
                self.currentPlayer.isHost = true
                for index in self.game.players.indices {
                    self.game.players[index].isHost = self.game.players[index].id == self.currentPlayer.id
                }
                if let index = self.game.players.firstIndex(where: { $0.id == self.currentPlayer.id }) {
                    self.game.players[index].isConnected = true
                    self.game.players[index].lastSeen = Date()
                }
                // Start a fresh host match rather than promoting a probe match:
                // a reused/colliding share code may have connected the probe to
                // a different room whose snapshots were correctly rejected.
                self.transport.connect(
                    shareCode: self.game.shareCode,
                    displayName: self.currentPlayer.name,
                    role: .host
                )
                self.advanceRevision()
                self.broadcastSnapshot()
                self.scheduleAuthorityReconciliationProbe()
            }
        } else {
            transport.connect(shareCode: game.shareCode, displayName: currentPlayer.name, role: .host)
        }
    }

    func joinGame(code: String) {
        guard let normalized = Game.normalizedShareCode(code) else {
            connectionStatus = "Enter the complete six-character game code."
            return
        }
        game.shareCode = normalized
        connectionIntentStarted = true
        transport.connect(shareCode: normalized, displayName: currentPlayer.name, role: .joiner)
    }

    func retryConnection() {
        guard connectionIntentStarted else {
            transport.connect(
                shareCode: game.shareCode,
                displayName: currentPlayer.name,
                role: isHost ? .host : .joiner
            )
            connectionIntentStarted = true
            return
        }
        transport.retryNow()
    }

    func applicationDidBecomeActive() {
        transport.applicationDidBecomeActive()
        refreshTimeRemaining()
        if connectionState == .connected {
            announceIdentity()
            sendLocationToHost(force: true)
        }
    }

    /// Intentional leave is distinct from transport loss. Clients explicitly
    /// remove themselves; an active host hands authority to a connected peer
    /// when possible, while lobby cancellation closes the room.
    func teardown() {
        guard !isTearingDown else { return }
        guard !hasUndeliveredFinalResult else {
            connectionStatus = "Waiting to deliver the final result to every player…"
            return
        }
        isTearingDown = true
        hostElectionTask?.cancel()
        recoveryProbeTask?.cancel()
        authorityReconciliationTask?.cancel()
        terminalFinalizationTask?.cancel()
        pingTimer?.invalidate()
        gameTimer?.invalidate()
        locationService.stopUpdating()

        var sentFinalMessage = false
        if game.state == .playing, isHost {
            if !transferAuthorityBeforeLeaving() {
                finishAuthoritatively(reason: "Host left the game")
            }
            sentFinalMessage = true
        } else if game.state == .lobby, isHost {
            transport.send(.endGame(reason: "Host closed the lobby"), delivery: .reliable)
            sentFinalMessage = true
        } else if !isHost, let hostPeer {
            transport.send(.leaveGame(playerId: currentPlayer.id), to: hostPeer, delivery: .reliable)
            sentFinalMessage = true
        }
        if sentFinalMessage {
            // `GKMatch.disconnect()` clears the transport outbox. Give the
            // immediately preceding reliable handoff/departure a brief chance
            // to enter Game Center before releasing the match.
            let transport = self.transport
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                transport.disconnect()
            }
        } else {
            transport.disconnect()
        }
    }

    private func wireNetwork() {
        transport.peers
            .sink { [weak self] peers in self?.peerConnectionCount = peers.filter { !$0.isLocal }.count }
            .store(in: &cancellables)

        transport.connectionStatus
            .sink { [weak self] in self?.connectionStatus = $0 }
            .store(in: &cancellables)

        transport.connectionState
            .sink { [weak self] state in self?.handleConnectionState(state) }
            .store(in: &cancellables)

        transport.queuedReliableMessageCount
            .sink { [weak self] in self?.queuedReliableMessageCount = $0 }
            .store(in: &cancellables)

        transport.allowsPersonalizedCommunication
            .sink { [weak self] allowed in self?.handleCommunicationPermission(allowed) }
            .store(in: &cancellables)

        transport.localPeer
            .compactMap { $0 }
            .sink { [weak self] peer in self?.bindLocalTransportIdentity(peer.id) }
            .store(in: &cancellables)

        transport.peerConnected
            .sink { [weak self] in self?.handlePeerConnected($0) }
            .store(in: &cancellables)

        transport.peerDisconnected
            .sink { [weak self] in self?.handlePeerDisconnected($0) }
            .store(in: &cancellables)

        transport.incoming
            .sink { [weak self] in
                self?.handleIncoming($0.message, from: $0.sender, senderRole: $0.senderRole)
            }
            .store(in: &cancellables)
    }

    private func handleConnectionState(_ state: TransportConnectionState) {
        connectionState = state
        guard !isTearingDown else { return }
        switch state {
        case .connected:
            if !transport.peers.value.filter({ !$0.isLocal }).isEmpty {
                authorityReconciliationTask?.cancel()
                authorityReconciliationTask = nil
            }
            if isHost, experiencedConnectionInterruption {
                let candidates = transport.peers.value
                    .compactMap { peerIdToPlayerId[$0.id] }
                    .filter { $0 != currentPlayer.id }
                    .sorted { uuidPrecedes($0, $1) }
                expectedElectionHostId = candidates.first
            }
            if isHost {
                transport.updateRole(.host)
            }
            announceIdentity()
            if isHost {
                broadcastSnapshot()
            } else {
                sendHelloToKnownHost()
            }
            sendLocationToHost(force: true)
            flushPendingAuthorityMessages()
        case .reconnecting, .failed:
            // A device that loses its own internet connection must keep trying
            // to rejoin the established host. Elect only when this device is
            // still connected to other room members and directly observes the
            // host disappear; otherwise a single cellular handoff could split
            // one room into two competing hosts.
            experiencedConnectionInterruption = true
        case .idle, .authenticating, .awaitingAuthentication, .matchmaking:
            break
        }
    }

    private func handleCommunicationPermission(_ allowed: Bool) {
        localAllowsPersonalizedCommunication = allowed
        currentPlayer.allowsCommunication = allowed
        if let index = game.players.firstIndex(where: { $0.id == currentPlayer.id }) {
            game.players[index].allowsCommunication = allowed
        }
        refreshChatAvailability()
        guard isHost else {
            if connectionState == .connected { announceIdentity() }
            return
        }
        advanceRevision()
        broadcastSnapshot()
    }

    private func bindLocalTransportIdentity(_ identity: String) {
        guard !identity.isEmpty else { return }
        if let existing = currentPlayer.transportIdentity, existing != identity {
            // A Game Center account switch cannot inherit another account's
            // recoverable app UUID. Stop before publishing ambiguous identity.
            exitReason = "This saved game belongs to a different Game Center account."
            onLeftGame.send(())
            return
        }
        let changed = currentPlayer.transportIdentity == nil
        currentPlayer.transportIdentity = identity
        if let index = game.players.firstIndex(where: { $0.id == currentPlayer.id }) {
            game.players[index].transportIdentity = identity
        }
        if changed, isHost { advanceRevision() }
    }

    private func handlePeerConnected(_ peer: TransportPeer) {
        guard !peer.isLocal, !isTearingDown else { return }
        sendHello(to: peer)
        soundService.playJoinChime()
        hapticsService.playerJoined()
    }

    private func handlePeerDisconnected(_ peer: TransportPeer) {
        guard !isTearingDown else { return }
        let playerId = peerIdToPlayerId[peer.id]

        // Presence changes even when the final peer loss has already moved the
        // transport to `reconnecting`. Keep the stable identity mapping so a
        // targeted reliable outbox item can still follow that Game Center ID.
        if let playerId, let index = game.players.firstIndex(where: { $0.id == playerId }) {
            game.players[index].isConnected = false
            game.players[index].lastSeen = Date()
            if isHost {
                advanceRevision()
                broadcastSnapshot()
            }
        }

        let lostHost = playerId == game.hostId || peer.id == hostPeer?.id
        let survivingPeers = transport.peers.value.filter { !$0.isLocal }
        if !isHost, game.state == .playing, lostHost, !survivingPeers.isEmpty {
            // Do not finish, erase the roster, or cover the map/chat. Keep the
            // cached host peer and recover/migrate after a short grace period.
            connectionStatus = "Host connection interrupted. Reconnecting…"
            scheduleHostElection(excluding: game.hostId)
        } else if !isHost, game.state == .playing, lostHost {
            connectionStatus = "Host connection interrupted. Rejoining…"
            scheduleIsolatedHostElection(excluding: game.hostId)
        } else if isHost, game.state == .playing, survivingPeers.isEmpty, game.hostEpoch > 0 {
            scheduleAuthorityReconciliationProbe()
        }
    }

    private func announceIdentity() {
        let peers = transport.peers.value.filter { !$0.isLocal }
        guard !peers.isEmpty else { return }
        for peer in peers { sendHello(to: peer) }
    }

    private func sendHello(to peer: TransportPeer) {
        var identity = currentPlayer
        identity.lastKnownLocation = nil
        identity.locationUpdatedAt = nil
        identity.isHost = isHost
        identity.isConnected = true
        identity.lastSeen = Date()
        identity.allowsCommunication = localAllowsPersonalizedCommunication
        transport.send(.hello(identity), to: peer, delivery: .reliable)
    }

    private func sendHelloToKnownHost() {
        guard let hostPeer else {
            announceIdentity()
            return
        }
        sendHello(to: hostPeer)
    }

    // MARK: Inbound routing and authentication

    private func handleIncoming(
        _ message: NetworkMessage,
        from peer: TransportPeer,
        senderRole: TransportRole
    ) {
        switch message {
        case .hello(let player):
            handleHello(player, from: peer, senderRole: senderRole)

        case .gameSnapshot(let snapshot):
            guard senderRole == .host,
                  peerIdToPlayerId[peer.id] == snapshot.hostId,
                  snapshot.players.first(where: { $0.id == snapshot.hostId })?.transportIdentity == peer.id else { return }
            if hasReceivedAuthoritativeSnapshot, snapshot.hostId != game.hostId {
                let isRecoveredMigration = isProbingForMigratedHost &&
                    snapshot.id == game.id && snapshot.hostEpoch > game.hostEpoch
                let isCompetingAuthority = isHost && snapshot.id == game.id &&
                    snapshot.hostEpoch > game.hostEpoch
                guard isRecoveredMigration || isCompetingAuthority ||
                        expectedElectionHostId == snapshot.hostId,
                      snapshot.hostEpoch > game.hostEpoch else { return }
            } else if isHost, snapshot.hostId == game.hostId {
                return
            }
            applySnapshot(snapshot, from: peer)

        case .location(let playerId, let coordinate):
            guard isHost, senderRole == .joiner,
                  game.state != .finished,
                  peerIdToPlayerId[peer.id] == playerId,
                  CLLocationCoordinate2DIsValid(coordinate.clCoordinate),
                  let index = game.players.firstIndex(where: { $0.id == playerId }) else { return }
            let previous = game.players[index]
            let movedDistance: CLLocationDistance = previous.lastKnownLocation.map {
                CLLocation(latitude: $0.latitude, longitude: $0.longitude).distance(
                    from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
                )
            } ?? .greatestFiniteMagnitude
            let rosterChanged = !previous.isConnected || movedDistance >= 3
            game.players[index].lastKnownLocation = coordinate
            game.players[index].locationUpdatedAt = Date()
            game.players[index].lastSeen = Date()
            game.players[index].isConnected = true
            if rosterChanged {
                advanceRevision()
                if game.state == .lobby { broadcastSnapshot() }
            }

        case .proximity(let revision, let readings):
            guard !isHost, senderRole == .host, isAuthoritative(peer), game.state == .playing,
                  revision >= lastAppliedProximityRevision else { return }
            lastAppliedProximityRevision = revision
            var fresh: [UUID: Double] = [:]
            for reading in readings where reading.distance.isFinite && reading.distance >= 0 {
                guard let player = game.players.first(where: { $0.id == reading.playerId }),
                      isTarget(player) else { continue }
                fresh[reading.playerId] = reading.distance
            }
            playerDistances = fresh

        case .chat(let message):
            guard (isHost && senderRole == .joiner) || (!isHost && senderRole == .host) else { return }
            handleChat(message, from: peer)

        case .chatHistory(let messages):
            guard !isHost, senderRole == .host,
                  allowsPersonalizedCommunication, isAuthoritative(peer) else { return }
            let validated = messages.prefix(Self.maximumChatHistory).compactMap(validatedRelayedMessage)
            mergeCanonicalChat(validated)
            validatedChatHistory.send(validated)

        case .endGame(let reason):
            guard !isHost, senderRole == .host, isAuthoritative(peer) else { return }
            let safeReason = String(reason.prefix(200))
            if game.state == .lobby {
                exitReason = safeReason
                onLeftGame.send(())
            } else {
                applyFinishedState(reason: safeReason)
                acknowledgeTerminalResult()
            }

        case .kicked(let playerId):
            guard !isHost, senderRole == .host,
                  isAuthoritative(peer), playerId == currentPlayer.id else { return }
            exitReason = "You were removed from the game by the host."
            onLeftGame.send(())

        case .leaveGame(let playerId):
            guard isHost, senderRole == .joiner,
                  peerIdToPlayerId[peer.id] == playerId else { return }
            removePlayerIntentionally(playerId)

        case .playerFound(let playerId):
            guard !isHost, senderRole == .host, isAuthoritative(peer) else { return }
            if let index = game.players.firstIndex(where: { $0.id == playerId }),
               !game.players[index].isFound {
                game.players[index].isFound = true
                game.players[index].foundAt = Date()
                if playerId == currentPlayer.id { currentPlayer = game.players[index] }
                playerDistances.removeValue(forKey: playerId)
                hapticsService.gameEnd()
            }

        case .foundClaim(let playerId):
            guard isHost, senderRole == .joiner,
                  game.state == .playing,
                  let reporterId = peerIdToPlayerId[peer.id],
                  let reporter = game.players.first(where: { $0.id == reporterId }),
                  reporter.role == .seeker,
                  reporter.isConnected else { return }
            applyPlayerFound(playerId)

        case .hostTransfer(let hostId, let hostEpoch, let revision):
            guard senderRole == .host else { return }
            handleHostTransfer(hostId: hostId, epoch: hostEpoch, revision: revision, from: peer)

        case .authorityHandoff(let snapshot, let departingPlayerId):
            guard senderRole == .host else { return }
            handleAuthorityHandoff(snapshot, departingPlayerId: departingPlayerId, from: peer)

        case .terminalAck(let gameId):
            guard isHost, senderRole == .joiner,
                  game.state == .finished, gameId == game.id,
                  let playerId = peerIdToPlayerId[peer.id],
                  game.players.contains(where: { $0.id == playerId }) else { return }
            if !game.terminalAcknowledgedPlayerIds.contains(playerId) {
                game.terminalAcknowledgedPlayerIds.append(playerId)
                advanceRevision()
            }
            // A targeted authoritative snapshot confirms receipt. Until this
            // arrives, the client keeps a small recovery tombstone and resends
            // its ACK after reconnect rather than leaving the host waiting.
            sendSnapshot(to: peer, playerId: playerId)
            finishTerminalDeliveryIfComplete()

        case .playerReport(let report):
            guard isHost, senderRole == .joiner,
                  peerIdToPlayerId[peer.id] == report.reporterId else { return }
            acceptPlayerReport(report, authenticatedReporterId: report.reporterId)
        }
    }

    private func handleHello(
        _ announced: Player,
        from peer: TransportPeer,
        senderRole: TransportRole
    ) {
        guard !peer.isLocal else { return }
        guard announced.id != currentPlayer.id,
              !bannedPlayerIDs.contains(announced.id),
              !game.blockedPlayerIds.contains(announced.id),
              !game.blockedTransportIdentities.contains(peer.id) else {
            transport.send(.kicked(playerId: announced.id), to: peer, delivery: .reliable)
            return
        }
        if let claimedIdentity = announced.transportIdentity, claimedIdentity != peer.id { return }
        if let bound = game.players.first(where: { $0.id == announced.id })?.transportIdentity,
           bound != peer.id {
            transport.send(.kicked(playerId: announced.id), to: peer, delivery: .reliable)
            return
        }
        if game.players.contains(where: {
            $0.id != announced.id && $0.transportIdentity == peer.id
        }) { return }
        if let existing = peerIdToPlayerId[peer.id], existing != announced.id { return }
        if let oldPeer = playerIdToPeer[announced.id], oldPeer.id != peer.id,
           transport.peers.value.contains(where: { $0.id == oldPeer.id }) {
            return // An active identity cannot be claimed by a second peer.
        }
        if let oldPeer = playerIdToPeer[announced.id], oldPeer.id != peer.id {
            peerIdToPlayerId.removeValue(forKey: oldPeer.id)
        }
        peerIdToPlayerId[peer.id] = announced.id
        playerIdToPeer[announced.id] = peer

        guard isHost else {
            if senderRole == .host {
                if hasReceivedAuthoritativeSnapshot, announced.id != game.hostId { return }
                hostPeer = peer
            }
            if let index = game.players.firstIndex(where: { $0.id == announced.id }) {
                game.players[index].isConnected = true
                game.players[index].lastSeen = Date()
                game.players[index].allowsCommunication = announced.allowsCommunication
                game.players[index].transportIdentity = peer.id
            }
            if senderRole == .host, announced.id == game.hostId { refreshChatAvailability() }
            return
        }

        if senderRole == .host {
            // Two authorities can briefly exist after an ambiguous two-device
            // partition. Persisted transport bindings make it safe to exchange
            // snapshots; higher epoch (then deterministic UUID order) wins.
            guard game.state == .playing,
                  game.players.contains(where: {
                      $0.id == announced.id && $0.transportIdentity == peer.id
                  }) else { return }
            sendSnapshot(to: peer, playerId: announced.id)
            return
        }

        var rosterChanged = false
        if let index = game.players.firstIndex(where: { $0.id == announced.id }) {
            let existing = game.players[index]
            rosterChanged = existing.name != PlayerName.sanitized(announced.name) ||
                !existing.isConnected ||
                existing.isHost != (announced.id == game.hostId) ||
                existing.allowsCommunication != announced.allowsCommunication ||
                existing.transportIdentity == nil
            game.players[index].name = PlayerName.sanitized(announced.name)
            game.players[index].isConnected = true
            game.players[index].lastSeen = Date()
            game.players[index].isHost = announced.id == game.hostId
            game.players[index].allowsCommunication = announced.allowsCommunication
            game.players[index].transportIdentity = peer.id
        } else {
            guard game.state == .lobby else {
                transport.send(.kicked(playerId: announced.id), to: peer, delivery: .reliable)
                return
            }
            guard game.players.count < 8 else {
                transport.send(.kicked(playerId: announced.id), to: peer, delivery: .reliable)
                return
            }
            var player = Player(
                id: announced.id,
                name: announced.name,
                role: .hider,
                isHost: false,
                allowsCommunication: announced.allowsCommunication,
                transportIdentity: peer.id
            )
            player.lastSeen = Date()
            game.players.append(player)
            rosterChanged = true
        }
        game.seekerCount = game.players.filter { $0.role == .seeker }.count
        if rosterChanged { advanceRevision() }
        sendSnapshot(to: peer, playerId: announced.id)
        sendChatHistory(to: peer, playerId: announced.id)
        if rosterChanged { broadcastSnapshot() }
    }

    private func isAuthoritative(_ peer: TransportPeer) -> Bool {
        peerIdToPlayerId[peer.id] == game.hostId
    }

    // MARK: Snapshot convergence and host migration

    private func applySnapshot(_ snapshot: Game, from peer: TransportPeer) {
        guard isValid(snapshot: snapshot),
              peerIdToPlayerId[peer.id] == snapshot.hostId else { return }
        playerIdToPeer[snapshot.hostId] = peer

        let authorityChanged = snapshot.hostEpoch != game.hostEpoch || snapshot.hostId != game.hostId
        guard (!hasReceivedAuthoritativeSnapshot && !isHost) ||
                authorityWins(hostId: snapshot.hostId, epoch: snapshot.hostEpoch) else { return }
        if !authorityChanged, hasReceivedAuthoritativeSnapshot, snapshot.revision <= game.revision { return }

        let previousState = game.state
        let previousPing = game.pingFrequency
        let localLocation = currentPlayer.lastKnownLocation
        let localLocationDate = currentPlayer.locationUpdatedAt
        game = snapshot
        hasReceivedAuthoritativeSnapshot = true
        isProbingForMigratedHost = false
        recoveryProbeTask?.cancel()
        recoveryProbeTask = nil
        authorityReconciliationTask?.cancel()
        authorityReconciliationTask = nil
        experiencedConnectionInterruption = false
        expectedElectionHostId = nil
        cachedBoundaryRadius = snapshot.boundary.radius
        hostPeer = peer
        adoptAuthority(hostId: snapshot.hostId, epoch: snapshot.hostEpoch)
        setCountdownAnchor(snapshot.timeRemaining)

        if let index = game.players.firstIndex(where: { $0.id == currentPlayer.id }) {
            currentPlayer = game.players[index]
            currentPlayer.isConnected = true
            currentPlayer.lastSeen = Date()
            currentPlayer.allowsCommunication = localAllowsPersonalizedCommunication
            if let localLocation {
                currentPlayer.lastKnownLocation = localLocation
                currentPlayer.locationUpdatedAt = localLocationDate
                game.players[index] = currentPlayer
            }
        }
        if let coordinate = currentPlayer.lastKnownLocation?.clCoordinate {
            updateBoundaryStatus(for: coordinate)
        }
        refreshTimeRemaining()
        refreshChatAvailability()

        if snapshot.state == .playing {
            locationService.beginGameplayUpdates()
            if previousState != .playing {
                startLocalTimers()
                onGameStarted.send(())
            } else if previousPing != snapshot.pingFrequency {
                startPingTimer()
            }
            showGameOver = false
        } else if snapshot.state == .finished {
            applyFinishedState(reason: snapshot.endReason ?? "Game over")
            acknowledgeTerminalResult()
        }

        playerDistances = playerDistances.filter { id, _ in
            game.players.contains { $0.id == id && isTarget($0) }
        }
        sendLocationToHost(force: true)
        flushPendingAuthorityMessages()
    }

    private func authorityWins(hostId: UUID, epoch: UInt64) -> Bool {
        if epoch > game.hostEpoch { return true }
        if epoch < game.hostEpoch { return false }
        return hostId == game.hostId || uuidPrecedes(hostId, game.hostId)
    }

    private func isValid(snapshot: Game) -> Bool {
        guard snapshot.shareCode == game.shareCode,
              !hasReceivedAuthoritativeSnapshot || snapshot.id == game.id,
              (1...8).contains(snapshot.players.count),
              Set(snapshot.players.map(\.id)).count == snapshot.players.count,
              snapshot.players.contains(where: { $0.id == snapshot.hostId }),
              snapshot.players.contains(where: { $0.id == currentPlayer.id }),
              snapshot.hostEpoch <= UInt64(UInt16.max),
              snapshot.seekerCount == snapshot.players.filter({ $0.role == .seeker }).count,
              snapshot.timeLimit.isFinite, (120...86_400).contains(snapshot.timeLimit),
              snapshot.timeRemaining.isFinite, snapshot.timeRemaining >= 0,
              snapshot.timeRemaining <= 86_400,
              snapshot.pingFrequency.isFinite, (5...60).contains(snapshot.pingFrequency),
              snapshot.boundary.coordinates.count <= 64,
              CLLocationCoordinate2DIsValid(snapshot.boundary.center),
              snapshot.boundary.coordinates.allSatisfy({
                  CLLocationCoordinate2DIsValid($0.clCoordinate)
              }),
              snapshot.players.allSatisfy({ player in
                  guard let coordinate = player.lastKnownLocation else { return true }
                  return CLLocationCoordinate2DIsValid(coordinate.clCoordinate)
              }),
              Set(snapshot.players.compactMap(\.transportIdentity)).count ==
                snapshot.players.compactMap(\.transportIdentity).count,
              snapshot.players.compactMap(\.transportIdentity).allSatisfy({
                  !$0.isEmpty && $0.utf8.count <= 256
              }),
              Set(snapshot.blockedPlayerIds).count == snapshot.blockedPlayerIds.count,
              Set(snapshot.blockedTransportIdentities).count == snapshot.blockedTransportIdentities.count,
              Set(snapshot.terminalAcknowledgedPlayerIds).count ==
                snapshot.terminalAcknowledgedPlayerIds.count,
              snapshot.blockedPlayerIds.count <= 64,
              snapshot.blockedTransportIdentities.count <= 64,
              snapshot.terminalAcknowledgedPlayerIds.count <= snapshot.players.count,
              Set(snapshot.players.map(\.id)).isDisjoint(with: snapshot.blockedPlayerIds),
              Set(snapshot.terminalAcknowledgedPlayerIds).isSubset(of: Set(snapshot.players.map(\.id))) else {
            return false
        }
        if let localIdentity = currentPlayer.transportIdentity {
            guard snapshot.players.first(where: { $0.id == currentPlayer.id })?.transportIdentity == localIdentity else {
                return false
            }
        }
        if snapshot.state == .playing {
            guard snapshot.startedAt != nil, snapshot.endsAt != nil else { return false }
        }
        return true
    }

    private func uuidPrecedes(_ lhs: UUID, _ rhs: UUID) -> Bool {
        lhs.uuidString < rhs.uuidString
    }

    private func adoptAuthority(hostId: UUID, epoch: UInt64) {
        game.hostId = hostId
        game.hostEpoch = epoch
        let shouldHost = hostId == currentPlayer.id
        if shouldHost && !isHost {
            refreshTimeRemaining()
            game.endsAt = Date().addingTimeInterval(game.timeRemaining)
            setCountdownAnchor(game.timeRemaining)
        }
        if shouldHost != isHost {
            isHost = shouldHost
            transport.updateRole(shouldHost ? .host : .joiner)
        }
        for index in game.players.indices {
            game.players[index].isHost = game.players[index].id == hostId
        }
        currentPlayer.isHost = shouldHost
        if shouldHost {
            hostPeer = nil
        } else if let peer = playerIdToPeer[hostId] {
            hostPeer = peer
        }
        refreshChatAvailability()
    }

    private func refreshChatAvailability() {
        let authorityAllows = isHost
            ? localAllowsPersonalizedCommunication
            : (game.players.first(where: { $0.id == game.hostId })?.allowsCommunication ?? true)
        let effective = localAllowsPersonalizedCommunication && authorityAllows
        guard effective != allowsPersonalizedCommunication else { return }
        allowsPersonalizedCommunication = effective
        if !effective {
            chatHistory.removeAll()
            nextChatSequence = 1
            pendingAuthorityMessages.removeAll { message in
                if case .chat = message { return true }
                return false
            }
        }
    }

    private func scheduleHostElection(excluding oldHostId: UUID) {
        guard game.state == .playing else { return }
        let connectedCandidates = Set(
            transport.peers.value.compactMap { peerIdToPlayerId[$0.id] }
        )
        .union([currentPlayer.id])
        .filter { candidate in
            candidate != oldHostId && game.players.contains(where: { $0.id == candidate })
        }
        .sorted { uuidPrecedes($0, $1) }
        guard let elected = connectedCandidates.first else { return }
        expectedElectionHostId = elected
        hostElectionTask?.cancel()
        hostElectionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.beginHostElection(excluding: oldHostId, elected: elected)
        }
    }

    /// GameKit's transparent reinvite grace handles most two-player handoffs.
    /// If the old host never returns, the lone survivor eventually promotes so
    /// the room remains recoverable. Ranking delays make the choice stable when
    /// several isolated survivors reach this fallback independently.
    private func scheduleIsolatedHostElection(excluding oldHostId: UUID) {
        guard game.state == .playing else { return }
        let candidates = game.players.map(\.id)
            .filter { $0 != oldHostId }
            .sorted { uuidPrecedes($0, $1) }
        guard let rank = candidates.firstIndex(of: currentPlayer.id) else { return }
        hostElectionTask?.cancel()
        let delay = UInt64(15 + rank * 10) * 1_000_000_000
        hostElectionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self,
                  self.game.state == .playing,
                  self.game.hostId == oldHostId,
                  !self.transport.peers.value.contains(where: { !$0.isLocal }) else { return }
            self.expectedElectionHostId = self.currentPlayer.id
            self.becomeHost(epoch: self.game.hostEpoch &+ 1)
        }
    }

    /// A promoted or restored authority periodically probes as a joiner when
    /// completely isolated. That creates a complementary Game Center request
    /// capable of meeting an older still-alive host; once matched, the higher
    /// epoch snapshot deterministically heals the temporary split.
    private func scheduleAuthorityReconciliationProbe() {
        guard game.state == .playing, isHost,
              !transport.peers.value.contains(where: { !$0.isLocal }) else { return }
        authorityReconciliationTask?.cancel()
        authorityReconciliationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled, let self, self.isHost,
                  self.game.state == .playing,
                  !self.transport.peers.value.contains(where: { !$0.isLocal }) else { return }
            self.transport.updateRole(.joiner)
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled, self.isHost,
                  self.game.state == .playing,
                  !self.transport.peers.value.contains(where: { !$0.isLocal }) else { return }
            self.transport.updateRole(.host)
            self.authorityReconciliationTask = nil
            self.scheduleAuthorityReconciliationProbe()
        }
    }

    private func beginHostElection(excluding oldHostId: UUID, elected: UUID) {
        guard game.state == .playing, game.hostId == oldHostId,
              expectedElectionHostId == elected else { return }
        if elected == currentPlayer.id {
            becomeHost(epoch: game.hostEpoch &+ 1)
        } else {
            transport.updateRole(.joiner)
            if let peer = playerIdToPeer[elected] {
                hostPeer = peer
                sendHello(to: peer)
            }
        }
    }

    private func becomeHost(epoch: UInt64) {
        guard game.state == .playing,
              expectedElectionHostId == nil || expectedElectionHostId == currentPlayer.id else { return }
        // Rebase the persisted wall deadline to this device's monotonic view
        // before it becomes authoritative. Wall clocks can differ noticeably
        // between devices and must not prematurely end a migrated round.
        refreshTimeRemaining()
        game.endsAt = Date().addingTimeInterval(game.timeRemaining)
        setCountdownAnchor(game.timeRemaining)
        game.hostEpoch = max(epoch, game.hostEpoch &+ 1)
        game.hostId = currentPlayer.id
        isHost = true
        hostPeer = nil
        transport.updateRole(.host)
        for index in game.players.indices {
            game.players[index].isHost = game.players[index].id == currentPlayer.id
        }
        currentPlayer.isHost = true
        rebaseChatSequenceForCurrentAuthority()
        advanceRevision()
        announceIdentity()
        transport.send(
            .hostTransfer(hostId: currentPlayer.id, hostEpoch: game.hostEpoch, revision: game.revision),
            delivery: .reliable
        )
        expectedElectionHostId = nil
        experiencedConnectionInterruption = false
        flushPendingAuthorityMessages()
        advanceRevision()
        broadcastSnapshot()
        if !transport.peers.value.contains(where: { !$0.isLocal }) {
            scheduleAuthorityReconciliationProbe()
        }
    }

    private func handleHostTransfer(
        hostId: UUID,
        epoch: UInt64,
        revision: UInt64,
        from peer: TransportPeer
    ) {
        guard game.players.contains(where: { $0.id == hostId }),
              peerIdToPlayerId[peer.id] == hostId,
              expectedElectionHostId == hostId,
              epoch > game.hostEpoch,
              authorityWins(hostId: hostId, epoch: epoch) else { return }
        playerIdToPeer[hostId] = peer
        game.revision = max(game.revision, revision)
        adoptAuthority(hostId: hostId, epoch: epoch)
        hostPeer = hostId == currentPlayer.id ? nil : playerIdToPeer[hostId]
        expectedElectionHostId = nil
        experiencedConnectionInterruption = false
        hostElectionTask?.cancel()
        authorityReconciliationTask?.cancel()
        authorityReconciliationTask = nil
        if hostId == currentPlayer.id {
            announceIdentity()
            advanceRevision()
            broadcastSnapshot()
        } else if let hostPeer {
            sendHello(to: hostPeer)
            sendLocationToHost(force: true)
        }
    }

    private func handleAuthorityHandoff(
        _ snapshot: Game,
        departingPlayerId: UUID,
        from peer: TransportPeer
    ) {
        // Only the already authenticated current host can delegate, and only
        // this device may receive the unredacted state naming it successor.
        guard game.state == .playing,
              peerIdToPlayerId[peer.id] == game.hostId,
              snapshot.id == game.id,
              snapshot.shareCode == game.shareCode,
              snapshot.hostId == currentPlayer.id,
              snapshot.hostEpoch == game.hostEpoch &+ 1,
              snapshot.revision > game.revision,
              departingPlayerId == game.hostId,
              snapshot.players.first(where: { $0.id == currentPlayer.id })?.transportIdentity == currentPlayer.transportIdentity,
              isValid(snapshot: snapshot) else { return }

        let previousState = game.state
        let localLocation = currentPlayer.lastKnownLocation
        let localLocationDate = currentPlayer.locationUpdatedAt
        // Establish authority before publishing the unredacted snapshot. Both
        // SwiftUI and synchronous Combine subscribers therefore observe the
        // full state only while this device is already the authenticated host.
        isHost = true
        currentPlayer.isHost = true
        hostPeer = nil
        transport.updateRole(.host)
        game = snapshot
        hasReceivedAuthoritativeSnapshot = true
        expectedElectionHostId = nil
        experiencedConnectionInterruption = false
        authorityReconciliationTask?.cancel()
        authorityReconciliationTask = nil
        adoptAuthority(hostId: currentPlayer.id, epoch: snapshot.hostEpoch)
        rebaseChatSequenceForCurrentAuthority()
        setCountdownAnchor(snapshot.timeRemaining)
        if let index = game.players.firstIndex(where: { $0.id == currentPlayer.id }) {
            currentPlayer = game.players[index]
            currentPlayer.isConnected = true
            currentPlayer.lastSeen = Date()
            if let localLocation {
                currentPlayer.lastKnownLocation = localLocation
                currentPlayer.locationUpdatedAt = localLocationDate
                game.players[index] = currentPlayer
            }
        }
        cachedBoundaryRadius = game.boundary.radius
        refreshTimeRemaining()
        if previousState == .playing { startLocalTimers() }

        // The departing authority is removed as part of the same transaction,
        // so a lost follow-up packet cannot leave an unwinnable ghost player.
        removePlayerIntentionally(departingPlayerId)
        announceIdentity()
        transport.send(
            .hostTransfer(
                hostId: currentPlayer.id,
                hostEpoch: game.hostEpoch,
                revision: game.revision
            ),
            delivery: .reliable
        )
        flushPendingAuthorityMessages()
        broadcastSnapshot()
    }

    private func transferAuthorityBeforeLeaving() -> Bool {
        let connectedIds = transport.peers.value.compactMap { peerIdToPlayerId[$0.id] }
            .filter { id in
                id != currentPlayer.id && game.players.contains(where: { $0.id == id })
            }
            .sorted { uuidPrecedes($0, $1) }
        guard let successor = connectedIds.first, let successorPeer = playerIdToPeer[successor] else { return false }
        var transferred = game
        transferred.hostEpoch = game.hostEpoch &+ 1
        transferred.hostId = successor
        transferred.revision = game.revision &+ 1
        for index in transferred.players.indices {
            transferred.players[index].isHost = transferred.players[index].id == successor
        }
        transport.send(
            .authorityHandoff(game: transferred, departingPlayerId: currentPlayer.id),
            to: successorPeer,
            delivery: .reliable
        )
        return true
    }

    private func advanceRevision() {
        guard isHost else { return }
        game.revision &+= 1
    }

    private func sendSnapshot(to peer: TransportPeer, playerId: UUID) {
        guard isHost, let player = game.players.first(where: { $0.id == playerId }) else { return }
        refreshTimeRemaining()
        transport.send(.gameSnapshot(game.redacted(for: player)), to: peer, delivery: .reliable)
    }

    private func broadcastSnapshot(delivery: TransportDelivery = .reliable) {
        guard isHost else { return }
        refreshTimeRemaining()
        for (playerId, peer) in playerIdToPeer {
            guard let player = game.players.first(where: { $0.id == playerId }) else { continue }
            transport.send(.gameSnapshot(game.redacted(for: player)), to: peer, delivery: delivery)
        }
    }

    // MARK: Location and boundary

    private func wireLocation() {
        locationService.$currentLocation
            .compactMap { $0 }
            .sink { [weak self] in self?.updateOwnLocation($0) }
            .store(in: &cancellables)

        locationService.$authorizationStatus
            .sink { [weak self] status in
                self?.hasUsableLocation = status == .authorizedWhenInUse || status == .authorizedAlways
            }
            .store(in: &cancellables)
    }

    private func updateOwnLocation(_ location: CLLocation) {
        guard CLLocationCoordinate2DIsValid(location.coordinate),
              location.horizontalAccuracy >= 0,
              location.timestamp.timeIntervalSinceNow > -60 else { return }
        let coordinate = CodableCoordinate(location.coordinate)
        currentPlayer.lastKnownLocation = coordinate
        currentPlayer.locationUpdatedAt = location.timestamp
        currentPlayer.lastSeen = Date()
        currentPlayer.isConnected = true
        if let index = game.players.firstIndex(where: { $0.id == currentPlayer.id }) {
            game.players[index].lastKnownLocation = coordinate
            game.players[index].locationUpdatedAt = location.timestamp
            game.players[index].lastSeen = Date()
            game.players[index].isConnected = true
        }
        hasUsableLocation = true
        updateBoundaryStatus(for: location.coordinate)
        if isHost {
            advanceRevision()
        } else {
            sendLocationToHost(location: location)
        }
    }

    private func sendLocationToHost(location: CLLocation? = nil, force: Bool = false) {
        guard !isHost, game.state != .finished, let hostPeer,
              let coordinate = currentPlayer.lastKnownLocation,
              let sampledAt = currentPlayer.locationUpdatedAt,
              abs(sampledAt.timeIntervalSinceNow) <= 30 else { return }
        let sample = location ?? CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let elapsed = Date().timeIntervalSince(lastLocationSentAt ?? .distantPast)
        let moved = lastLocationSent.map { sample.distance(from: $0) } ?? .greatestFiniteMagnitude
        guard force || elapsed >= 5 || moved >= 5 else { return }
        transport.send(
            .location(playerId: currentPlayer.id, coordinate: coordinate),
            to: hostPeer,
            delivery: .unreliable
        )
        lastLocationSentAt = Date()
        lastLocationSent = sample
    }

    private func updateBoundaryStatus(for coordinate: CLLocationCoordinate2D) {
        isInsideBoundary = !game.boundary.isDefined || game.boundary.contains(coordinate)
    }

    func addBoundaryPoint(_ coordinate: CLLocationCoordinate2D) {
        guard CLLocationCoordinate2DIsValid(coordinate) else { return }
        boundaryPoints.append(coordinate)
    }

    func undoBoundaryPoint() { _ = boundaryPoints.popLast() }
    func clearBoundary() { boundaryPoints.removeAll() }

    func finalizeBoundary() {
        guard isHost, game.state == .lobby, boundaryPoints.count >= 3,
              boundaryPoints.allSatisfy(CLLocationCoordinate2DIsValid) else { return }
        let centerLat = boundaryPoints.map(\.latitude).reduce(0, +) / Double(boundaryPoints.count)
        let centerLon = boundaryPoints.map(\.longitude).reduce(0, +) / Double(boundaryPoints.count)
        game.boundary = GameBoundary(
            coordinates: boundaryPoints.map(CodableCoordinate.init),
            centerLatitude: centerLat,
            centerLongitude: centerLon
        )
        cachedBoundaryRadius = game.boundary.radius
        isSettingBoundary = false
        if let coordinate = currentPlayer.lastKnownLocation?.clCoordinate { updateBoundaryStatus(for: coordinate) }
        advanceRevision()
        broadcastSnapshot()
    }

    @discardableResult
    func useCircularBoundary(radius: Double = 300) -> Bool {
        guard isHost, game.state == .lobby, radius.isFinite, radius >= 50, radius <= 5_000,
              let center = locationService.currentLocation?.coordinate,
              CLLocationCoordinate2DIsValid(center) else {
            startError = "We need a recent location before creating a play area."
            return false
        }
        let coords = circlePoints(center: center, radius: radius, sides: 16)
        boundaryPoints = coords
        game.boundary = GameBoundary(
            coordinates: coords.map(CodableCoordinate.init),
            centerLatitude: center.latitude,
            centerLongitude: center.longitude
        )
        cachedBoundaryRadius = game.boundary.radius
        isSettingBoundary = false
        updateBoundaryStatus(for: center)
        advanceRevision()
        broadcastSnapshot()
        return true
    }

    private func circlePoints(center: CLLocationCoordinate2D, radius: Double, sides: Int) -> [CLLocationCoordinate2D] {
        let latPerMeter = 1.0 / 111_111.0
        let longitudeScale = max(abs(cos(center.latitude * .pi / 180)), 0.01)
        let lonPerMeter = 1.0 / (111_111.0 * longitudeScale)
        return (0..<sides).map { index in
            let theta = Double(index) * 2 * .pi / Double(sides)
            return CLLocationCoordinate2D(
                latitude: center.latitude + sin(theta) * radius * latPerMeter,
                longitude: center.longitude + cos(theta) * radius * lonPerMeter
            )
        }
    }

    // MARK: Roles and game lifecycle

    func toggleRole(for playerId: UUID) {
        guard isHost, game.state == .lobby,
              let index = game.players.firstIndex(where: { $0.id == playerId }) else { return }
        let currentCount = game.players.filter { $0.role == .seeker }.count
        let newRole: PlayerRole = game.players[index].role == .seeker ? .hider : .seeker
        let newCount = currentCount + (newRole == .seeker ? 1 : -1)
        guard newCount >= 1, newCount < game.players.count else { return }
        game.players[index].role = newRole
        game.seekerCount = newCount
        syncCurrentPlayerFromRoster()
        advanceRevision()
        broadcastSnapshot()
    }

    func setSeekerCount(_ desiredCount: Int) {
        guard isHost, game.state == .lobby, game.players.count >= 2 else { return }
        let desired = min(max(desiredCount, 1), game.players.count - 1)
        var seekers = game.players.indices.filter { game.players[$0].role == .seeker }
        if seekers.count < desired {
            let candidates = game.players.indices.filter { game.players[$0].role == .hider }.shuffled()
            for index in candidates.prefix(desired - seekers.count) { game.players[index].role = .seeker }
        } else if seekers.count > desired {
            seekers.shuffle()
            for index in seekers.prefix(seekers.count - desired) { game.players[index].role = .hider }
        }
        game.seekerCount = desired
        syncCurrentPlayerFromRoster()
        advanceRevision()
        broadcastSnapshot()
    }

    func assignRolesRandomly(seekerCount: Int) {
        guard isHost, game.state == .lobby, game.players.count >= 2 else { return }
        let count = min(max(seekerCount, 1), game.players.count - 1)
        let seekerIds = Set(game.players.map(\.id).shuffled().prefix(count))
        for index in game.players.indices {
            game.players[index].role = seekerIds.contains(game.players[index].id) ? .seeker : .hider
        }
        game.seekerCount = count
        syncCurrentPlayerFromRoster()
        advanceRevision()
        broadcastSnapshot()
    }

    @discardableResult
    func startGame() -> Bool {
        guard isHost, game.state == .lobby else { return false }
        startError = nil
        guard game.players.count >= 2 else { return failStart("At least two players are needed to start.") }
        guard game.players.allSatisfy(\.isConnected) else { return failStart("Wait for every player to reconnect before starting.") }
        let seekers = game.players.filter { $0.role == .seeker }.count
        guard seekers >= 1, seekers < game.players.count else {
            return failStart("Choose at least one seeker and one hider.")
        }
        guard let location = locationService.currentLocation,
              location.timestamp.timeIntervalSinceNow > -60 else {
            locationService.requestPermission()
            return failStart("We need your recent location before the game can begin.")
        }
        if !game.boundary.isDefined, !useCircularBoundary() { return false }
        guard game.boundary.contains(location.coordinate) else {
            return failStart("Move inside the play area before starting the game.")
        }
        let now = Date()
        guard game.players.allSatisfy({ player in
            guard let coordinate = player.lastKnownLocation?.clCoordinate,
                  let updatedAt = player.locationUpdatedAt else { return false }
            return abs(updatedAt.timeIntervalSince(now)) <= 30 && game.boundary.contains(coordinate)
        }) else {
            return failStart("Every player needs a recent location inside the play area.")
        }

        game.seekerCount = seekers
        for index in game.players.indices {
            game.players[index].isFound = false
            game.players[index].foundAt = nil
        }
        game.state = .playing
        game.startedAt = now
        game.endsAt = now.addingTimeInterval(game.timeLimit)
        game.endReason = nil
        game.terminalAcknowledgedPlayerIds = []
        game.terminalDeliveryCompletedAt = nil
        setCountdownAnchor(game.timeLimit)
        refreshTimeRemaining()
        advanceRevision()
        broadcastSnapshot()
        locationService.beginGameplayUpdates()
        startLocalTimers()
        soundService.playGameStart()
        hapticsService.pingTap()
        onGameStarted.send(())
        return true
    }

    private func failStart(_ message: String) -> Bool {
        startError = message
        return false
    }

    func endGame(reason: String = "Game ended by host") {
        guard isHost, game.state != .finished else { return }
        finishAuthoritatively(reason: reason)
    }

    private func finishAuthoritatively(reason: String) {
        let safeReason = String(reason.prefix(200))
        game.state = .finished
        game.endsAt = Date()
        game.timeRemaining = 0
        game.endReason = safeReason
        game.terminalAcknowledgedPlayerIds = [currentPlayer.id]
        game.terminalDeliveryCompletedAt = nil
        advanceRevision()
        broadcastSnapshot()
        transport.send(.endGame(reason: safeReason), delivery: .reliable)
        applyFinishedState(reason: safeReason)
        finishTerminalDeliveryIfComplete()
    }

    private func applyFinishedState(reason: String, notify: Bool = true) {
        let shouldNotify = notify && !showGameOver
        game.state = .finished
        if let endsAt = game.endsAt {
            if endsAt > Date() { game.endsAt = Date() }
        } else {
            game.endsAt = Date()
        }
        game.timeRemaining = 0
        game.endReason = reason
        gameOverMessage = reason
        showGameOver = true
        pingTimer?.invalidate()
        gameTimer?.invalidate()
        countdownAnchor = nil
        locationService.stopUpdating()
        if shouldNotify {
            soundService.playGameEnd()
            hapticsService.gameEnd()
        }
    }

    private func acknowledgeTerminalResult() {
        guard !isHost, game.state == .finished else { return }
        guard !game.terminalAcknowledgedPlayerIds.contains(currentPlayer.id) else {
            lastTerminalAckSentAt = nil
            return
        }
        let now = Date()
        if let lastTerminalAckSentAt,
           now.timeIntervalSince(lastTerminalAckSentAt) < 1 { return }
        lastTerminalAckSentAt = now
        sendToAuthority(.terminalAck(gameId: game.id))
    }

    private func finishTerminalDeliveryIfComplete() {
        guard isHost, game.state == .finished,
              game.pendingTerminalPlayerIds.isEmpty else { return }
        if game.terminalDeliveryCompletedAt == nil {
            game.terminalDeliveryCompletedAt = Date()
        }
        isFinalizingFinalResult = true
        terminalFinalizationTask?.cancel()
        terminalFinalizationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.isFinalizingFinalResult = false
            self.terminalFinalizationTask = nil
        }
        transport.finishSessionDiscovery()
    }

    func leaveGame() {
        teardown()
        onLeftGame.send(())
    }

    func addTime(_ seconds: TimeInterval) {
        guard isHost, game.state == .playing else { return }
        let amount = min(max(0, seconds), min(3_600, 86_400 - game.timeLimit))
        game.timeLimit += amount
        refreshTimeRemaining()
        let newRemaining = min(86_400, game.timeRemaining + amount)
        game.endsAt = Date().addingTimeInterval(newRemaining)
        setCountdownAnchor(newRemaining)
        game.timeRemaining = newRemaining
        advanceRevision()
        broadcastSnapshot()
    }

    func updateTimeLimit(_ timeLimit: TimeInterval) {
        guard isHost, game.state == .lobby else { return }
        let value = min(max(timeLimit, 120), 7_200)
        game.timeLimit = value
        game.timeRemaining = value
        advanceRevision()
        broadcastSnapshot()
    }

    func updatePingFrequency(_ frequency: TimeInterval) {
        guard isHost, game.state != .finished else { return }
        game.pingFrequency = min(max(frequency, 5), 60)
        if game.state == .playing { startPingTimer() }
        advanceRevision()
        broadcastSnapshot()
    }

    func kickPlayer(_ playerId: UUID) {
        guard isHost, playerId != currentPlayer.id,
              game.players.contains(where: { $0.id == playerId }) else { return }
        if let peer = playerIdToPeer[playerId] {
            transport.send(.kicked(playerId: playerId), to: peer, delivery: .reliable)
        }
        bannedPlayerIDs.insert(playerId)
        if !game.blockedPlayerIds.contains(playerId) {
            game.blockedPlayerIds.append(playerId)
        }
        if let identity = game.players.first(where: { $0.id == playerId })?.transportIdentity,
           !game.blockedTransportIdentities.contains(identity) {
            game.blockedTransportIdentities.append(identity)
        }
        removePlayerIntentionally(playerId)
        moderationReports.removeAll { $0.reportedPlayerId == playerId }
    }

    func reportPlayer(_ playerId: UUID, messageId: UUID?, excerpt: String) {
        guard playerId != currentPlayer.id,
              game.players.contains(where: { $0.id == playerId }) else { return }
        let report = PlayerReport(
            reporterId: currentPlayer.id,
            reportedPlayerId: playerId,
            messageId: messageId,
            excerpt: excerpt
        )
        if isHost {
            acceptPlayerReport(report, authenticatedReporterId: currentPlayer.id)
        } else {
            sendToAuthority(.playerReport(report))
        }
    }

    func dismissReport(_ reportId: UUID) {
        guard isHost else { return }
        moderationReports.removeAll { $0.id == reportId }
    }

    private func acceptPlayerReport(
        _ incoming: PlayerReport,
        authenticatedReporterId: UUID
    ) {
        guard game.players.contains(where: { $0.id == authenticatedReporterId }),
              game.players.contains(where: { $0.id == incoming.reportedPlayerId }),
              authenticatedReporterId != incoming.reportedPlayerId,
              incoming.reporterId == authenticatedReporterId,
              !moderationReports.contains(where: { $0.id == incoming.id }) else { return }

        let verifiedExcerpt: String
        if let messageId = incoming.messageId,
           let message = chatHistory.first(where: {
               $0.id == messageId && $0.senderId == incoming.reportedPlayerId
           }) {
            verifiedExcerpt = message.text
        } else {
            verifiedExcerpt = incoming.excerpt
        }
        let canonical = PlayerReport(
            id: incoming.id,
            reporterId: authenticatedReporterId,
            reportedPlayerId: incoming.reportedPlayerId,
            messageId: incoming.messageId,
            excerpt: verifiedExcerpt,
            createdAt: Date()
        )
        moderationReports.append(canonical)
        if moderationReports.count > 20 {
            moderationReports.removeFirst(moderationReports.count - 20)
        }
    }

    private func removePlayerIntentionally(_ playerId: UUID) {
        game.players.removeAll { $0.id == playerId }
        game.terminalAcknowledgedPlayerIds.removeAll { $0 == playerId }
        if let peer = playerIdToPeer.removeValue(forKey: playerId) {
            peerIdToPlayerId.removeValue(forKey: peer.id)
        }
        playerDistances.removeValue(forKey: playerId)
        game.seekerCount = game.players.filter { $0.role == .seeker }.count
        advanceRevision()
        if game.state == .playing {
            let hiders = game.players.filter { $0.role == .hider && !$0.isFound }
            let seekers = game.players.filter { $0.role == .seeker }
            if seekers.isEmpty { finishAuthoritatively(reason: "Hiders win — no seekers remain."); return }
            if hiders.isEmpty { finishAuthoritatively(reason: "Seekers win — all hiders found!"); return }
        }
        broadcastSnapshot()
        finishTerminalDeliveryIfComplete()
    }

    func markPlayerFound(_ playerId: UUID) {
        guard game.state == .playing,
              currentPlayer.role == .seeker,
              let target = game.players.first(where: { $0.id == playerId }),
              target.role == .hider, !target.isFound else { return }
        if isHost {
            applyPlayerFound(playerId)
        } else {
            sendToAuthority(.foundClaim(playerId: playerId))
        }
    }

    private func applyPlayerFound(_ playerId: UUID) {
        guard let index = game.players.firstIndex(where: { $0.id == playerId }),
              game.players[index].role == .hider,
              !game.players[index].isFound else { return }
        game.players[index].isFound = true
        game.players[index].foundAt = Date()
        if playerId == currentPlayer.id { currentPlayer = game.players[index] }
        playerDistances.removeValue(forKey: playerId)
        advanceRevision()
        transport.send(.playerFound(playerId: playerId), delivery: .reliable)
        broadcastSnapshot()
        hapticsService.gameEnd()
        if game.players.filter({ $0.role == .hider && !$0.isFound }).isEmpty {
            finishAuthoritatively(reason: "Seekers win — all hiders found!")
        }
    }

    private func syncCurrentPlayerFromRoster() {
        if let player = game.players.first(where: { $0.id == currentPlayer.id }) { currentPlayer = player }
    }

    // MARK: Timers and proximity

    private func startLocalTimers() {
        startPingTimer()
        startGameTimer()
    }

    private func startPingTimer() {
        pingTimer?.invalidate()
        let timer = Timer(timeInterval: min(max(game.pingFrequency, 5), 60), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.performPing() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pingTimer = timer
        performPing()
    }

    private func startGameTimer() {
        gameTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickGameTimer() }
        }
        RunLoop.main.add(timer, forMode: .common)
        gameTimer = timer
        tickGameTimer()
    }

    private func tickGameTimer() {
        guard game.state == .playing else { gameTimer?.invalidate(); return }
        refreshTimeRemaining()
        if isHost, game.timeRemaining <= 0 {
            finishAuthoritatively(reason: "Time's up — hiders win!")
        }
    }

    private func refreshTimeRemaining() {
        guard game.state == .playing else { return }
        if let anchor = countdownAnchor {
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - anchor.uptime)
            var remaining = max(0, anchor.remaining - elapsed)
            if isHost, let endsAt = game.endsAt {
                // The monotonic anchor prevents a clock change from extending a
                // round; the persisted wall deadline still catches suspension
                // and relaunch where no in-process monotonic anchor survives.
                remaining = min(remaining, max(0, endsAt.timeIntervalSinceNow))
            }
            game.timeRemaining = remaining
        } else if let endsAt = game.endsAt {
            game.timeRemaining = max(0, endsAt.timeIntervalSinceNow)
        }
    }

    private func setCountdownAnchor(_ remaining: TimeInterval) {
        countdownAnchor = (
            remaining: max(0, min(remaining, 86_400)),
            uptime: ProcessInfo.processInfo.systemUptime
        )
    }

    private func performPing() {
        guard game.state == .playing else { return }
        refreshTimeRemaining()
        if isHost {
            broadcastSnapshot(delivery: .unreliable)
            sendProximityUpdates()
        } else {
            sendLocationToHost(force: true)
        }
        updateDistances()
        soundService.playPingTick()
        hapticsService.pingTap()
        let strongest = targetPlayers.map { proximity(for: $0.id) }.max() ?? 0
        if strongest > 0.1 { hapticsService.proximityFeedback(intensity: Float(strongest)) }
    }

    private func updateDistances() {
        guard isHost, let myLocation = currentPlayer.lastKnownLocation else { return }
        let origin = CLLocation(latitude: myLocation.latitude, longitude: myLocation.longitude)
        var fresh: [UUID: Double] = [:]
        for player in targetPlayers {
            guard let location = player.lastKnownLocation else { continue }
            fresh[player.id] = origin.distance(from: CLLocation(latitude: location.latitude, longitude: location.longitude))
        }
        playerDistances = fresh
    }

    private func sendProximityUpdates() {
        guard isHost else { return }
        for (playerId, peer) in playerIdToPeer {
            guard let recipient = game.players.first(where: { $0.id == playerId }),
                  recipient.isConnected,
                  let location = recipient.lastKnownLocation else { continue }
            let origin = CLLocation(latitude: location.latitude, longitude: location.longitude)
            let readings = game.players.compactMap { candidate -> ProximityReading? in
                guard candidate.id != recipient.id,
                      candidate.role != recipient.role,
                      !candidate.isFound,
                      let targetLocation = candidate.lastKnownLocation else { return nil }
                let target = CLLocation(latitude: targetLocation.latitude, longitude: targetLocation.longitude)
                return ProximityReading(playerId: candidate.id, distance: origin.distance(from: target))
            }
            transport.send(
                .proximity(revision: game.revision, readings: readings),
                to: peer,
                delivery: .unreliable
            )
        }
    }

    // MARK: Validated, recoverable chat

    func sendChat(_ message: Message) {
        guard allowsPersonalizedCommunication,
              isValid(message: message, from: currentPlayer) else { return }
        if isHost {
            acceptAndRelayChat(message, sender: currentPlayer)
        } else {
            sendToAuthority(.chat(message))
        }
    }

    /// Seeds the bounded canonical log after process recovery. Only messages
    /// that already carry a host-assigned sequence enter history. Optimistic
    /// local drafts retain their UUID and are safely requeued; the host either
    /// sequences them once or returns its existing canonical copy on hello.
    func restoreChatHistory(_ restored: [Message]) {
        var seen = Set<UUID>()
        let valid = restored
            .sorted {
                if $0.sequence != $1.sequence { return $0.sequence < $1.sequence }
                return $0.timestamp < $1.timestamp
            }
            .filter { message in
                guard message.sequence > 0,
                      seen.insert(message.id).inserted,
                      let sender = game.players.first(where: { $0.id == message.senderId }) else { return false }
                return isValid(message: message, from: sender)
            }
        chatHistory = Array(valid.suffix(Self.maximumChatHistory))
        game.lastChatSequence = max(game.lastChatSequence, chatHistory.map(\.sequence).max() ?? 0)
        rebaseChatSequenceForCurrentAuthority()

        let pendingDrafts = restored.filter {
            $0.sequence == 0 && $0.senderId == currentPlayer.id &&
                isValid(message: $0, from: currentPlayer)
        }
        let alreadyQueuedIds = Set(pendingAuthorityMessages.compactMap { message -> UUID? in
            guard case .chat(let chat) = message else { return nil }
            return chat.id
        })
        for draft in pendingDrafts where !alreadyQueuedIds.contains(draft.id) {
            pendingAuthorityMessages.append(.chat(draft))
        }
        if pendingAuthorityMessages.count > 100 {
            pendingAuthorityMessages.removeFirst(pendingAuthorityMessages.count - 100)
        }
    }

    private func handleChat(_ message: Message, from peer: TransportPeer) {
        guard allowsPersonalizedCommunication else { return }
        if isHost {
            guard let playerId = peerIdToPlayerId[peer.id],
                  playerId == message.senderId,
                  let sender = game.players.first(where: { $0.id == playerId }),
                  sender.allowsCommunication,
                  isValid(message: message, from: sender) else { return }
            acceptAndRelayChat(message, sender: sender)
        } else {
            guard isAuthoritative(peer), let validated = validatedRelayedMessage(message) else { return }
            mergeCanonicalChat([validated])
            validatedChat.send(validated)
        }
    }

    private func mergeCanonicalChat(_ incoming: [Message]) {
        var byId: [UUID: Message] = [:]
        for message in chatHistory { byId[message.id] = message }
        for message in incoming where message.sequence > 0 {
            if let existing = byId[message.id], existing.sequence > message.sequence { continue }
            byId[message.id] = message
        }
        chatHistory = byId.values.sorted { lhs, rhs in
            if lhs.sequence != rhs.sequence { return lhs.sequence < rhs.sequence }
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
            return lhs.id.uuidString < rhs.id.uuidString
        }.suffix(Self.maximumChatHistory).map { $0 }
        nextChatSequence = max(nextChatSequence, (chatHistory.map(\.sequence).max() ?? 0) &+ 1)
    }

    private func acceptAndRelayChat(_ message: Message, sender: Player) {
        guard !chatHistory.contains(where: { $0.id == message.id }) else { return }
        rebaseChatSequenceForCurrentAuthority()
        guard nextChatSequence > game.lastChatSequence else { return }
        let assignedSequence = nextChatSequence
        let clean = Message(
            id: message.id,
            senderId: sender.id,
            senderName: sender.name,
            channel: message.channel,
            text: message.text,
            timestamp: Date(),
            sequence: assignedSequence
        )
        game.lastChatSequence = assignedSequence
        if assignedSequence < UInt64.max { nextChatSequence = assignedSequence + 1 }
        chatHistory.append(clean)
        if chatHistory.count > Self.maximumChatHistory {
            chatHistory.removeFirst(chatHistory.count - Self.maximumChatHistory)
        }
        validatedChat.send(clean)

        let recipients = playerIdToPeer.compactMap { playerId, peer -> TransportPeer? in
            guard let player = game.players.first(where: { $0.id == playerId }),
                  player.allowsCommunication,
                  channel(clean.channel, includes: player) else { return nil }
            return peer
        }
        transport.send(.chat(clean), to: recipients, delivery: .reliable)
    }

    /// Reserve the top 16 sequence bits for authority epoch. Even if an old
    /// host dies before a team-private message's watermark reaches the future
    /// host, the next epoch occupies a disjoint monotonically ordered range.
    private func rebaseChatSequenceForCurrentAuthority() {
        guard isHost else { return }
        let floor = game.hostEpoch << 48
        let afterWatermark = game.lastChatSequence < UInt64.max
            ? game.lastChatSequence + 1
            : UInt64.max
        nextChatSequence = max(nextChatSequence, floor + 1, afterWatermark)
    }

    private func validatedRelayedMessage(_ message: Message) -> Message? {
        guard let sender = game.players.first(where: { $0.id == message.senderId }),
              sender.allowsCommunication,
              isValid(message: message, from: sender),
              channel(message.channel, includes: currentPlayer) else { return nil }
        return Message(
            id: message.id,
            senderId: sender.id,
            senderName: sender.name,
            channel: message.channel,
            text: message.text,
            timestamp: message.timestamp,
            sequence: message.sequence
        )
    }

    private func sendChatHistory(to peer: TransportPeer, playerId: UUID) {
        guard isHost, allowsPersonalizedCommunication,
              let player = game.players.first(where: { $0.id == playerId }),
              player.allowsCommunication else { return }
        let filtered = chatHistory.filter { channel($0.channel, includes: player) }
        // Stay well below the transport's 64 KiB envelope limit. History is
        // independently mergeable by sequence, so multiple reliable chunks
        // preserve the complete bounded log without an oversized silent drop.
        var chunk: [Message] = []
        for message in filtered {
            let candidate = chunk + [message]
            let byteCount = (try? JSONEncoder().encode(NetworkMessage.chatHistory(candidate)).count) ?? .max
            if byteCount > 48 * 1_024, !chunk.isEmpty {
                transport.send(.chatHistory(chunk), to: peer, delivery: .reliable)
                chunk = [message]
            } else {
                chunk = candidate
            }
        }
        if !chunk.isEmpty {
            transport.send(.chatHistory(chunk), to: peer, delivery: .reliable)
        }
    }

    private func isValid(message: Message, from player: Player) -> Bool {
        let text = Message.sanitizedText(message.text)
        guard message.senderId == player.id, !text.isEmpty,
              !Message.containsObjectionableContent(text) else { return false }
        return channel(message.channel, includes: player)
    }

    private func channel(_ channel: ChatChannel, includes player: Player) -> Bool {
        switch channel {
        case .everyone: return true
        case .seekers: return player.role == .seeker
        case .hiders: return player.role == .hider
        }
    }

    private func sendToAuthority(_ message: NetworkMessage) {
        if let hostPeer,
           peerIdToPlayerId[hostPeer.id] == game.hostId,
           transport.peers.value.contains(where: { $0.id == hostPeer.id }) {
            transport.send(message, to: hostPeer, delivery: .reliable)
        } else {
            pendingAuthorityMessages.append(message)
            if pendingAuthorityMessages.count > 100 {
                pendingAuthorityMessages.removeFirst(pendingAuthorityMessages.count - 100)
            }
        }
    }

    private func flushPendingAuthorityMessages() {
        guard !pendingAuthorityMessages.isEmpty else { return }
        let pending = pendingAuthorityMessages
        pendingAuthorityMessages.removeAll()
        if isHost {
            for message in pending {
                switch message {
                case .chat(let chat):
                    sendChat(chat)
                case .foundClaim(let playerId):
                    markPlayerFound(playerId)
                case .terminalAck:
                    finishTerminalDeliveryIfComplete()
                case .playerReport(let report):
                    acceptPlayerReport(report, authenticatedReporterId: report.reporterId)
                default:
                    break
                }
            }
            return
        }
        guard let hostPeer,
              peerIdToPlayerId[hostPeer.id] == game.hostId,
              transport.peers.value.contains(where: { $0.id == hostPeer.id }) else {
            pendingAuthorityMessages = pending
            return
        }
        for message in pending {
            if case .chat(let chat) = message {
                guard allowsPersonalizedCommunication,
                      isValid(message: chat, from: currentPlayer) else { continue }
            }
            transport.send(message, to: hostPeer, delivery: .reliable)
        }
    }

    // MARK: Derived state

    var canStartGame: Bool {
        let now = Date()
        guard isHost, game.state == .lobby, game.players.count >= 2,
              game.players.allSatisfy(\.isConnected),
              game.players.allSatisfy({ player in
                  guard let coordinate = player.lastKnownLocation?.clCoordinate,
                        let updatedAt = player.locationUpdatedAt else { return false }
                  return abs(updatedAt.timeIntervalSince(now)) <= 30 &&
                      (!game.boundary.isDefined || game.boundary.contains(coordinate))
              }),
              locationService.currentLocation != nil,
              !game.boundary.isDefined || isInsideBoundary else { return false }
        let seekers = game.players.filter { $0.role == .seeker }.count
        return seekers >= 1 && seekers < game.players.count
    }

    var startReadinessMessage: String? {
        if game.players.count < 2 { return "Waiting for at least one more player." }
        if !game.players.allSatisfy(\.isConnected) { return "Waiting for every player to reconnect." }
        let seekers = game.players.filter { $0.role == .seeker }.count
        if seekers == 0 || seekers == game.players.count { return "Choose at least one seeker and one hider." }
        if locationService.currentLocation == nil { return "Waiting for your location to set the play area." }
        let now = Date()
        if game.players.contains(where: { player in
            guard let coordinate = player.lastKnownLocation?.clCoordinate,
                  let updatedAt = player.locationUpdatedAt else { return true }
            return abs(updatedAt.timeIntervalSince(now)) > 30 ||
                (game.boundary.isDefined && !game.boundary.contains(coordinate))
        }) {
            return "Waiting for every player to be located inside the play area."
        }
        if game.boundary.isDefined && !isInsideBoundary { return "Move inside the play area before starting." }
        return nil
    }

    var gameTimeString: String {
        let seconds = max(0, Int(ceil(game.timeRemaining)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    func proximity(for playerId: UUID) -> Double {
        guard let distance = playerDistances[playerId] else { return 0 }
        let radius = max(cachedBoundaryRadius ?? game.boundary.radius, 1)
        return min(1, max(0, 1 - distance / radius))
    }

    func proximityColor(for playerId: UUID) -> Color {
        Color(hue: 0.58 * (1 - proximity(for: playerId)), saturation: 0.85, brightness: 0.95)
    }

    func proximityIntensity(for playerId: UUID) -> Double { 0.35 + proximity(for: playerId) * 0.55 }

    func distanceString(for playerId: UUID) -> String {
        guard let distance = playerDistances[playerId] else { return "—" }
        return distance < 1_000 ? String(format: "%.0fm", distance) : String(format: "%.1fkm", distance / 1_000)
    }

    var targetPlayers: [Player] { game.players.filter { $0.id != currentPlayer.id && isTarget($0) } }
    var allOtherPlayers: [Player] { game.players.filter { $0.id != currentPlayer.id } }
    func isTarget(_ player: Player) -> Bool { player.role != currentPlayer.role && !player.isFound }
    func player(for id: UUID) -> Player? { game.players.first { $0.id == id } }
    var boundaryCoordinates: [CLLocationCoordinate2D] { game.boundary.coordinates.map(\.clCoordinate) }
    var mapCenter: CLLocationCoordinate2D { currentPlayer.lastKnownLocation?.clCoordinate ?? game.boundary.center }
}
