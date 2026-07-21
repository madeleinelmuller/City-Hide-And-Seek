import Combine
import Foundation
@preconcurrency import GameKit
import Network
import UIKit

/// Internet realtime transport backed by Apple's Game Center network.
///
/// This does not require a paid or developer-operated backend. A canonical
/// six-character share code selects a classic Game Center `playerGroup`, while
/// complementary `playerAttributes` require every completed match to contain
/// at least one host and one joiner. The exact code is also carried in a wire
/// envelope, preventing a player-group hash collision from crossing rooms.
@MainActor
final class GameKitService: NSObject, RealtimeTransport {
    let connectionState = CurrentValueSubject<TransportConnectionState, Never>(.idle)
    let connectionStatus = CurrentValueSubject<String?, Never>(nil)
    let incoming = PassthroughSubject<TransportInbound, Never>()
    let peers = CurrentValueSubject<[TransportPeer], Never>([])
    let localPeer = CurrentValueSubject<TransportPeer?, Never>(nil)
    let isConnected = CurrentValueSubject<Bool, Never>(false)
    let peerConnected = PassthroughSubject<TransportPeer, Never>()
    let peerDisconnected = PassthroughSubject<TransportPeer, Never>()
    let authenticationViewController = CurrentValueSubject<UIViewController?, Never>(nil)
    let allowsPersonalizedCommunication = CurrentValueSubject<Bool, Never>(true)
    let queuedReliableMessageCount = CurrentValueSubject<Int, Never>(0)

    private struct ConnectionIntent: Equatable {
        let shareCode: String
        let displayName: String
        let role: TransportRole
    }

    private struct WireEnvelope: Codable {
        let protocolVersion: Int
        let shareCode: String
        let senderRole: TransportRole
        let message: NetworkMessage
    }

    private struct PendingReliableSend {
        let data: Data
        /// `nil` means broadcast to all peers available when this item flushes.
        var targetIDs: Set<String>?
    }

    private enum Constants {
        static let protocolVersion = 2
        static let minimumPlayers = 2
        static let maximumPlayers = 8
        static let maximumOutboxCount = 128
        static let maximumReliablePayloadBytes = 64 * 1_024
        static let maximumUnreliablePayloadBytes = 1_000
        static let hostAttribute: UInt32 = 0xFFFF_0000
        static let joinerAttribute: UInt32 = 0x0000_FFFF
        static let maximumReconnectDelay: Double = 30
    }

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let pathMonitor = NWPathMonitor()
    private let pathMonitorQueue = DispatchQueue(label: "org.themullers.madeleine.seek.network-path")

    private var foregroundCancellable: AnyCancellable?
    private var reconnectTask: Task<Void, Never>?
    private var disconnectionGraceTask: Task<Void, Never>?
    private var addPlayersRetryTask: Task<Void, Never>?
    private var intent: ConnectionIntent?
    private var match: GKMatch?
    private var matchmakingInFlight = false
    private var addingPlayersInFlight = false
    private var acceptingAdditionalPlayers = false
    private var matchmakingToken = 0
    private var reconnectAttempt = 0
    private var hasViableNetworkPath = true
    private var knownPlayersByID: [String: GKPlayer] = [:]
    private var connectedPlayerIDs = Set<String>()
    private var outbox: [PendingReliableSend] = []

    override init() {
        super.init()

        foregroundCancellable = NotificationCenter.default
            .publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.applicationDidBecomeActive()
                }
            }

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let isAvailable = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.networkPathDidChange(isAvailable: isAvailable)
            }
        }
        pathMonitor.start(queue: pathMonitorQueue)
    }

    deinit {
        reconnectTask?.cancel()
        disconnectionGraceTask?.cancel()
        addPlayersRetryTask?.cancel()
        foregroundCancellable?.cancel()
        pathMonitor.cancel()
    }

    // MARK: - Lifecycle

    func connect(shareCode: String, displayName: String, role: TransportRole) {
        let code = Self.canonicalShareCode(shareCode)
        guard code.count == 6 else {
            disconnect()
            fail("Enter the complete six-character game code.")
            return
        }

        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = name.isEmpty ? "Player" : String(name.prefix(24))

        cancelPendingWork()
        tearDownMatch(emitDisconnects: true)
        knownPlayersByID.removeAll()
        clearOutbox()

        intent = ConnectionIntent(shareCode: code, displayName: safeName, role: role)
        acceptingAdditionalPlayers = role == .host
        reconnectAttempt = 0
        allowsPersonalizedCommunication.send(true)
        beginAuthenticationIfNeeded()
    }

    func updateRole(_ role: TransportRole) {
        guard let currentIntent = intent else { return }
        guard currentIntent.role != role else { return }
        let wasSearchingForInitialMatch = match == nil && matchmakingInFlight
        let mustCancelLocalSearch = wasSearchingForInitialMatch || addingPlayersInFlight

        intent = ConnectionIntent(
            shareCode: currentIntent.shareCode,
            displayName: currentIntent.displayName,
            role: role
        )

        if mustCancelLocalSearch {
            matchmakingToken += 1
            matchmakingInFlight = false
            addingPlayersInFlight = false
            addPlayersRetryTask?.cancel()
            addPlayersRetryTask = nil
            GKMatchmaker.shared().cancel()
        }

        switch role {
        case .host:
            acceptingAdditionalPlayers = true
            if match != nil {
                beginAddingPlayersIfHost()
            } else if GKLocalPlayer.local.isAuthenticated {
                startMatchmaking()
            } else {
                beginAuthenticationIfNeeded()
            }

        case .joiner:
            acceptingAdditionalPlayers = false
            addPlayersRetryTask?.cancel()
            addPlayersRetryTask = nil
            if wasSearchingForInitialMatch {
                startMatchmaking()
            }
        }
    }

    func finishSessionDiscovery() {
        finishMatchmaking()
    }

    func disconnect() {
        let wasHost = intent?.role == .host
        intent = nil
        acceptingAdditionalPlayers = false
        reconnectAttempt = 0
        cancelPendingWork()
        if wasHost, let match {
            GKMatchmaker.shared().finishMatchmaking(for: match)
        }
        transition(to: .idle, status: nil)
        tearDownMatch(emitDisconnects: true)
        knownPlayersByID.removeAll()
        clearOutbox()
        authenticationViewController.send(nil)
        localPeer.send(nil)
        allowsPersonalizedCommunication.send(true)
    }

    func reconnect() {
        guard intent != nil else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        cancelMatchmaking()
        reconnectAttempt += 1

        guard hasViableNetworkPath else {
            transition(
                to: .reconnecting(attempt: reconnectAttempt),
                status: "Waiting for an internet connection…"
            )
            tearDownMatch(emitDisconnects: true)
            return
        }

        transition(
            to: .reconnecting(attempt: reconnectAttempt),
            status: "Reconnecting through Game Center…"
        )
        tearDownMatch(emitDisconnects: true)
        beginAuthenticationIfNeeded()
    }

    func retryNow() {
        reconnect()
    }

    func applicationDidBecomeActive() {
        guard intent != nil else { return }
        if match != nil, !connectedPlayerIDs.isEmpty {
            transition(to: .connected, status: nil)
            flushOutbox()
            return
        }
        if !matchmakingInFlight {
            reconnect()
        }
    }

    /// Stops the host's background search for additional lobby players.
    /// The service invokes this automatically when it sends a finished game
    /// snapshot. During play, the host deliberately remains discoverable so a
    /// temporarily disconnected participant can rejoin by the same code.
    func finishMatchmaking() {
        guard intent?.role == .host else { return }
        acceptingAdditionalPlayers = false
        addingPlayersInFlight = false
        addPlayersRetryTask?.cancel()
        addPlayersRetryTask = nil
        if let match {
            GKMatchmaker.shared().finishMatchmaking(for: match)
        }
    }

    // MARK: - Send

    func send(_ message: NetworkMessage, delivery: TransportDelivery) {
        guard let encoded = encode(message) else { return }
        send(
            encoded,
            targetIDs: nil,
            delivery: effectiveDelivery(delivery, byteCount: encoded.count),
            queuesWhenUnavailable: delivery == .reliable
        )
    }

    func send(
        _ message: NetworkMessage,
        to peer: TransportPeer,
        delivery: TransportDelivery
    ) {
        send(message, to: [peer], delivery: delivery)
    }

    func send(
        _ message: NetworkMessage,
        to peers: [TransportPeer],
        delivery: TransportDelivery
    ) {
        let targetIDs = Set(peers.lazy.filter { !$0.isLocal }.map(\.id))
        guard !targetIDs.isEmpty, let encoded = encode(message) else { return }
        send(
            encoded,
            targetIDs: targetIDs,
            delivery: effectiveDelivery(delivery, byteCount: encoded.count),
            queuesWhenUnavailable: delivery == .reliable
        )
    }

    private func encode(_ message: NetworkMessage) -> Data? {
        guard let intent else {
            connectionStatus.send("Not connected to a game.")
            return nil
        }
        do {
            let envelope = WireEnvelope(
                protocolVersion: Constants.protocolVersion,
                shareCode: intent.shareCode,
                senderRole: intent.role,
                message: message
            )
            let data = try encoder.encode(envelope)
            guard data.count <= Constants.maximumReliablePayloadBytes else {
                connectionStatus.send("That update is too large to send safely.")
                return nil
            }
            return data
        } catch {
            connectionStatus.send("Couldn’t prepare an update: \(error.localizedDescription)")
            return nil
        }
    }

    private func effectiveDelivery(
        _ requested: TransportDelivery,
        byteCount: Int
    ) -> TransportDelivery {
        // GameKit's unreliable datagrams are deliberately small. Promote a
        // larger state update instead of silently losing it.
        if requested == .unreliable, byteCount > Constants.maximumUnreliablePayloadBytes {
            return .reliable
        }
        return requested
    }

    private func send(
        _ data: Data,
        targetIDs: Set<String>?,
        delivery: TransportDelivery,
        queuesWhenUnavailable: Bool
    ) {
        let durableTargetIDs = targetIDs ?? {
            let knownIDs = Set(knownPlayersByID.keys)
            return knownIDs.isEmpty ? nil : knownIDs
        }()

        guard let match else {
            if queuesWhenUnavailable {
                enqueue(data, targetIDs: durableTargetIDs)
            }
            return
        }

        let intendedIDs: Set<String>
        if let targetIDs {
            intendedIDs = targetIDs
        } else if queuesWhenUnavailable, let durableTargetIDs {
            intendedIDs = durableTargetIDs
        } else {
            intendedIDs = connectedPlayerIDs
        }

        let availableIDs = intendedIDs.intersection(connectedPlayerIDs)
        let availablePlayers = availableIDs.compactMap { knownPlayersByID[$0] }
        let unavailableIDs = intendedIDs.subtracting(availableIDs)

        guard !availablePlayers.isEmpty else {
            if queuesWhenUnavailable {
                enqueue(data, targetIDs: durableTargetIDs)
            }
            return
        }

        do {
            try match.send(
                data,
                to: availablePlayers,
                dataMode: delivery == .reliable ? .reliable : .unreliable
            )
            if queuesWhenUnavailable, !unavailableIDs.isEmpty {
                enqueue(data, targetIDs: unavailableIDs)
            }
        } catch {
            if queuesWhenUnavailable {
                enqueue(data, targetIDs: durableTargetIDs)
            }
            scheduleReconnect(reason: "Send interrupted: \(error.localizedDescription)")
        }
    }

    // MARK: - Authentication

    private func beginAuthenticationIfNeeded() {
        guard intent != nil else { return }
        let player = GKLocalPlayer.local
        if player.isAuthenticated {
            authenticationViewController.send(nil)
            authenticated(player)
            return
        }

        transition(to: .authenticating, status: "Connecting to Game Center…")
        player.authenticateHandler = { [weak self] viewController, error in
            Task { @MainActor [weak self] in
                self?.handleAuthentication(
                    player: player,
                    viewController: viewController,
                    error: error
                )
            }
        }
    }

    private func handleAuthentication(
        player: GKLocalPlayer,
        viewController: UIViewController?,
        error: Error?
    ) {
        guard intent != nil else { return }
        if let viewController {
            authenticationViewController.send(viewController)
            transition(
                to: .awaitingAuthentication,
                status: "Finish signing in to Game Center to play online."
            )
            return
        }

        authenticationViewController.send(nil)
        if player.isAuthenticated {
            authenticated(player)
            return
        }

        let message = error.map { "Game Center sign-in failed: \($0.localizedDescription)" }
            ?? "Sign in to Game Center to play online."
        fail(message)
    }

    private func authenticated(_ player: GKLocalPlayer) {
        guard let intent else { return }

        allowsPersonalizedCommunication.send(!player.isPersonalizedCommunicationRestricted)
        guard !player.isMultiplayerGamingRestricted else {
            fail("Multiplayer games are restricted for this Game Center account.")
            return
        }

        localPeer.send(
            TransportPeer(
                id: player.gamePlayerID,
                displayName: intent.displayName,
                isLocal: true
            )
        )
        startMatchmaking()
    }

    // MARK: - Matchmaking and reconnect

    private func startMatchmaking() {
        guard let intent, match == nil, !matchmakingInFlight else { return }
        guard hasViableNetworkPath else {
            transition(
                to: .reconnecting(attempt: max(reconnectAttempt, 1)),
                status: "Waiting for an internet connection…"
            )
            return
        }

        matchmakingInFlight = true
        matchmakingToken += 1
        let token = matchmakingToken
        let request = makeMatchRequest(for: intent)

        if reconnectAttempt == 0 {
            transition(to: .matchmaking(attempt: 1), status: "Finding players with code \(intent.shareCode)…")
        } else {
            transition(
                to: .reconnecting(attempt: reconnectAttempt),
                status: "Rejoining game \(intent.shareCode)…"
            )
        }

        GKMatchmaker.shared().findMatch(for: request) { [weak self] match, error in
            Task { @MainActor [weak self] in
                self?.matchmakingCompleted(match: match, error: error, token: token)
            }
        }
    }

    private func matchmakingCompleted(match: GKMatch?, error: Error?, token: Int) {
        guard token == matchmakingToken, intent != nil else { return }
        matchmakingInFlight = false

        if let error {
            scheduleReconnect(reason: matchmakingFailureMessage(for: error))
            return
        }
        guard let match else {
            scheduleReconnect(reason: "Game Center did not return a match.")
            return
        }

        install(match)
    }

    private func install(_ newMatch: GKMatch) {
        tearDownMatch(emitDisconnects: true)
        match = newMatch
        newMatch.delegate = self

        let newlyConnected = newMatch.players.map { player -> TransportPeer in
            knownPlayersByID[player.gamePlayerID] = player
            connectedPlayerIDs.insert(player.gamePlayerID)
            return transportPeer(for: player)
        }
        publishPeerList()

        guard !connectedPlayerIDs.isEmpty else {
            transition(to: .matchmaking(attempt: max(reconnectAttempt, 1)), status: "Waiting for players…")
            return
        }

        reconnectAttempt = 0
        reconnectTask?.cancel()
        reconnectTask = nil
        transition(to: .connected, status: nil)
        // Replay older reliable work before peerConnected prompts gameplay to
        // send its newest authoritative snapshot.
        flushOutbox()
        guard match === newMatch, !connectedPlayerIDs.isEmpty else { return }
        newlyConnected.forEach { peerConnected.send($0) }
        beginAddingPlayersIfHost()
    }

    private func beginAddingPlayersIfHost() {
        guard let intent,
              intent.role == .host,
              acceptingAdditionalPlayers,
              hasViableNetworkPath,
              let match,
              connectedPlayerIDs.count + 1 < Constants.maximumPlayers,
              !addingPlayersInFlight else { return }

        addingPlayersInFlight = true
        let currentMatch = match
        let matchIdentifier = ObjectIdentifier(currentMatch)
        let token = matchmakingToken
        GKMatchmaker.shared().addPlayers(
            to: currentMatch,
            matchRequest: makeMatchRequest(for: intent)
        ) { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self,
                      token == self.matchmakingToken,
                      self.match.map(ObjectIdentifier.init) == matchIdentifier else { return }
                self.addingPlayersInFlight = false
                if let error {
                    if self.connectedPlayerIDs.isEmpty {
                        self.scheduleReconnect(
                            reason: "Couldn’t reopen the lobby: \(error.localizedDescription)"
                        )
                    } else if self.acceptingAdditionalPlayers {
                        self.scheduleAddPlayersRetry()
                    }
                }
            }
        }
    }

    private func scheduleAddPlayersRetry() {
        addPlayersRetryTask?.cancel()
        addPlayersRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.addPlayersRetryTask = nil
            self.beginAddingPlayersIfHost()
        }
    }

    private func makeMatchRequest(for intent: ConnectionIntent) -> GKMatchRequest {
        let request = GKMatchRequest()
        request.minPlayers = Constants.minimumPlayers
        request.maxPlayers = Constants.maximumPlayers
        request.playerGroup = Self.playerGroup(for: intent.shareCode)
        request.playerAttributes = intent.role == .host
            ? Constants.hostAttribute
            : Constants.joinerAttribute
        // A nil queue selects classic matching, where playerGroup and
        // playerAttributes are honored without App Store Connect rule setup.
        request.queueName = nil
        return request
    }

    private func scheduleReconnect(reason: String) {
        guard intent != nil else { return }
        cancelMatchmaking()
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempt += 1

        guard hasViableNetworkPath else {
            transition(
                to: .reconnecting(attempt: reconnectAttempt),
                status: "Waiting for an internet connection…"
            )
            tearDownMatch(emitDisconnects: true)
            return
        }

        let power = min(max(reconnectAttempt - 1, 0), 5)
        let baseDelay = min(pow(2, Double(power)), Constants.maximumReconnectDelay)
        let delay = min(baseDelay + Double.random(in: 0...0.35), Constants.maximumReconnectDelay)
        transition(
            to: .reconnecting(attempt: reconnectAttempt),
            status: "\(reason) Retrying in \(Int(ceil(delay)))s…"
        )
        tearDownMatch(emitDisconnects: true)

        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.intent != nil else { return }
            self.reconnectTask = nil
            self.beginAuthenticationIfNeeded()
        }
    }

    /// A Game Center sign-in sheet only proves that the device account can
    /// authenticate. It does not prove this bundle ID has a live Game Center
    /// game record in the same environment as the other device. Preserve the
    /// NSError domain/code in the on-device status so a configuration failure
    /// is distinguishable from a momentary matchmaking timeout.
    private func matchmakingFailureMessage(for error: Error) -> String {
        let error = error as NSError
        let diagnostic = "\(error.domain) \(error.code)"

        if error.domain == "GKErrorDomain" {
            return "Game Center couldn’t create this match (\(diagnostic)): \(error.localizedDescription). Verify Game Center is enabled for this app’s bundle ID in App Store Connect and that both devices run the same TestFlight/App Store environment."
        }

        return "Game Center couldn’t connect (\(diagnostic)): \(error.localizedDescription)"
    }

    private func networkPathDidChange(isAvailable: Bool) {
        let wasAvailable = hasViableNetworkPath
        hasViableNetworkPath = isAvailable
        guard intent != nil else { return }

        if !isAvailable {
            if !isConnected.value {
                reconnectTask?.cancel()
                reconnectTask = nil
                transition(
                    to: .reconnecting(attempt: max(reconnectAttempt, 1)),
                    status: "Waiting for an internet connection…"
                )
            } else {
                connectionStatus.send("Internet unavailable. Reconnection will resume automatically.")
            }
        } else if !wasAvailable {
            if isConnected.value {
                connectionStatus.send(nil)
                flushOutbox()
                beginAddingPlayersIfHost()
            } else {
                reconnect()
            }
        }
    }

    // MARK: - Outbox

    private func enqueue(_ data: Data, targetIDs: Set<String>?) {
        if outbox.count >= Constants.maximumOutboxCount {
            outbox.removeFirst(outbox.count - Constants.maximumOutboxCount + 1)
            connectionStatus.send("Connection is unstable; the oldest queued update was discarded.")
        }
        outbox.append(PendingReliableSend(data: data, targetIDs: targetIDs))
        queuedReliableMessageCount.send(outbox.count)
    }

    private func flushOutbox() {
        guard let match, !connectedPlayerIDs.isEmpty, !outbox.isEmpty else { return }

        var remaining: [PendingReliableSend] = []
        var firstSendError: Error?
        for var pending in outbox {
            let intendedIDs = pending.targetIDs ?? connectedPlayerIDs
            let availableIDs = intendedIDs.intersection(connectedPlayerIDs)
            let availablePlayers = availableIDs.compactMap { knownPlayersByID[$0] }

            guard !availablePlayers.isEmpty else {
                remaining.append(pending)
                continue
            }

            do {
                try match.send(pending.data, to: availablePlayers, dataMode: .reliable)
                if let targetIDs = pending.targetIDs {
                    let unresolved = targetIDs.subtracting(availableIDs)
                    if !unresolved.isEmpty {
                        pending.targetIDs = unresolved
                        remaining.append(pending)
                    }
                }
            } catch {
                remaining.append(pending)
                if firstSendError == nil { firstSendError = error }
            }
        }

        outbox = remaining
        queuedReliableMessageCount.send(outbox.count)
        if let firstSendError {
            scheduleReconnect(
                reason: "Queued updates are waiting to resend: \(firstSendError.localizedDescription)"
            )
        }
    }

    private func clearOutbox() {
        outbox.removeAll()
        queuedReliableMessageCount.send(0)
    }

    // MARK: - Helpers

    private func transportPeer(for player: GKPlayer) -> TransportPeer {
        TransportPeer(id: player.gamePlayerID, displayName: player.displayName, isLocal: false)
    }

    private func publishPeerList() {
        let current = connectedPlayerIDs
            .compactMap { id -> TransportPeer? in
                knownPlayersByID[id].map(transportPeer(for:))
            }
            .sorted {
                if $0.displayName == $1.displayName { return $0.id < $1.id }
                return $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
        peers.send(current)
    }

    private func transition(to state: TransportConnectionState, status: String?) {
        connectionState.send(state)
        connectionStatus.send(status)
        isConnected.send(state == .connected)
    }

    private func fail(_ message: String) {
        cancelPendingWork()
        transition(to: .failed(message: message), status: message)
        tearDownMatch(emitDisconnects: true)
    }

    private func cancelPendingWork() {
        reconnectTask?.cancel()
        reconnectTask = nil
        disconnectionGraceTask?.cancel()
        disconnectionGraceTask = nil
        addPlayersRetryTask?.cancel()
        addPlayersRetryTask = nil
        cancelMatchmaking()
    }

    private func cancelMatchmaking() {
        matchmakingToken += 1
        matchmakingInFlight = false
        addingPlayersInFlight = false
        GKMatchmaker.shared().cancel()
    }

    private func tearDownMatch(emitDisconnects: Bool) {
        disconnectionGraceTask?.cancel()
        disconnectionGraceTask = nil
        let disconnected = emitDisconnects ? peers.value : []
        match?.delegate = nil
        match?.disconnect()
        match = nil
        connectedPlayerIDs.removeAll()
        peers.send([])
        isConnected.send(false)
        disconnected.forEach { peerDisconnected.send($0) }
    }

    private static func canonicalShareCode(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        let scalars = value
            .uppercased()
            .unicodeScalars
            .filter { allowed.contains($0) }
        return String(String.UnicodeScalarView(scalars).prefix(6))
    }

    private static func playerGroup(for shareCode: String) -> Int {
        // Generated codes use exactly six base-32 glyphs, so decode them
        // directly into a unique 30-bit Game Center group. This avoids the
        // otherwise needless chance of two valid rooms hashing to one match.
        let alphabet = Array("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")
        let digitByCharacter = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map {
            ($0.element, UInt32($0.offset))
        })
        var decoded: UInt32 = 0
        var isGeneratedCode = shareCode.count == 6
        for character in shareCode {
            guard let digit = digitByCharacter[character] else {
                isGeneratedCode = false
                break
            }
            decoded = decoded * 32 + digit
        }
        if isGeneratedCode { return Int(decoded) + 1 }

        // Compatibility fallback for any legacy six-character code that used
        // ambiguous hexadecimal glyphs. The full code is still wire-verified.
        var hash: UInt32 = 2_166_136_261
        for byte in "hide-and-seek-v1|\(shareCode)".utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        let group = Int(hash & 0x7FFF_FFFF)
        return group == 0 ? 1 : group
    }
}

// MARK: - GKMatchDelegate

extension GameKitService: GKMatchDelegate {
    nonisolated func match(
        _ match: GKMatch,
        didReceive data: Data,
        fromRemotePlayer player: GKPlayer
    ) {
        Task { @MainActor in
            guard match === self.match,
                  data.count <= Constants.maximumReliablePayloadBytes,
                  let intent = self.intent,
                  let envelope = try? self.decoder.decode(WireEnvelope.self, from: data),
                  envelope.protocolVersion == Constants.protocolVersion,
                  envelope.shareCode == intent.shareCode else { return }

            self.knownPlayersByID[player.gamePlayerID] = player
            self.incoming.send(
                TransportInbound(
                    sender: self.transportPeer(for: player),
                    senderRole: envelope.senderRole,
                    message: envelope.message
                )
            )
        }
    }

    nonisolated func match(
        _ match: GKMatch,
        player: GKPlayer,
        didChange state: GKPlayerConnectionState
    ) {
        Task { @MainActor [weak self] in
            guard let self, match === self.match else { return }
            let id = player.gamePlayerID
            let peer = self.transportPeer(for: player)

            switch state {
            case .connected:
                self.disconnectionGraceTask?.cancel()
                self.disconnectionGraceTask = nil
                self.knownPlayersByID[id] = player
                let inserted = self.connectedPlayerIDs.insert(id).inserted
                self.publishPeerList()
                self.reconnectAttempt = 0
                self.transition(to: .connected, status: nil)
                self.flushOutbox()
                guard self.match === match, self.connectedPlayerIDs.contains(id) else { return }
                if inserted { self.peerConnected.send(peer) }
                self.beginAddingPlayersIfHost()

            case .disconnected:
                let wasConnected = self.connectedPlayerIDs.remove(id) != nil
                self.publishPeerList()
                if self.connectedPlayerIDs.isEmpty {
                    // Give GameKit's two-player reinvite mechanism a short
                    // chance to repair a transient handoff before rematching.
                    self.transition(
                        to: .reconnecting(attempt: max(self.reconnectAttempt + 1, 1)),
                        status: "Connection interrupted. Restoring the match…"
                    )
                    if wasConnected { self.peerDisconnected.send(peer) }
                    let matchIdentifier = ObjectIdentifier(match)
                    self.disconnectionGraceTask?.cancel()
                    self.disconnectionGraceTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 8_000_000_000)
                        guard !Task.isCancelled,
                              let self,
                              self.match.map(ObjectIdentifier.init) == matchIdentifier,
                              self.connectedPlayerIDs.isEmpty else { return }
                        self.disconnectionGraceTask = nil
                        self.scheduleReconnect(reason: "The other players disconnected.")
                    }
                } else {
                    if wasConnected { self.peerDisconnected.send(peer) }
                    // Only the host adds players to an existing match. Keeping
                    // this search alive is what lets a dropped participant use
                    // the same share code to return to a multi-player game.
                    self.beginAddingPlayersIfHost()
                }

            case .unknown:
                self.connectionStatus.send("A player’s connection is uncertain…")

            @unknown default:
                self.connectionStatus.send("Game Center reported an unknown player state.")
            }
        }
    }

    nonisolated func match(_ match: GKMatch, didFailWithError error: Error?) {
        Task { @MainActor in
            guard match === self.match else { return }
            self.scheduleReconnect(
                reason: "Game Center connection lost: \(error?.localizedDescription ?? "Unknown error")"
            )
        }
    }

    /// GameKit only offers transparent reinvitation for two-player matches.
    /// Multi-player failures fall back to the bounded exponential rematch path.
    nonisolated func match(
        _ match: GKMatch,
        shouldReinviteDisconnectedPlayer player: GKPlayer
    ) -> Bool {
        true
    }
}
