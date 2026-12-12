import CryptoKit
import Foundation
@preconcurrency import GameKit
import Network
import Security
import UIKit

/// One active Game Center room. The game owns delivery retries and host election.
/// Only authenticated, room-scoped peer IDs cross this boundary.
@MainActor
final class GameLink: NSObject {
    var onIdentity: ((String, Bool) -> Void)?
    var onPeers: ((Set<String>) -> Void)?
    var onData: ((Data, String) -> Void)?
    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?

    private static let capacity = 8
    private var session: UUID?
    private var code = ""
    private var group = 0
    private var hosting = false
    private var identity: RoomKey?
    private var canChat = false
    private var signIn: UIViewController?
    private var monitor: NWPathMonitor?
    private var online = true
    private var timer: Task<Void, Never>?

    private var match: GKMatch?
    private var channels: [String: Channel] = [:]  // Local GameKit routes, scoped to this match.
    private var verified = Set<String>()
    private var search: UUID?
    private var deadline = ContinuousClock.now
    private var nextSearch = ContinuousClock.now
    private var lastPeer = ContinuousClock.now
    private var backoff = 1
    private var status = ""

    deinit {
        timer?.cancel()
        monitor?.cancel()
        match?.disconnect()
    }

    func connect(code: String, hosting: Bool) {
        stop()
        guard let group = Self.groupNumber(code) else {
            onFailure?("Enter the six characters shown on the host’s phone.")
            return
        }
        self.code = code
        self.group = group
        self.hosting = hosting
        let token = UUID()
        session = token
        deadline = .now + .seconds(45)
        show("Connecting to Game Center…")

        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status != .unsatisfied
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == token, self.online != available else { return }
                self.online = available
                if !available {
                    self.cancelSearch()
                    self.show("Waiting for internet…")
                } else {
                    self.resume()
                }
            }
        }
        monitor.start(queue: .main)

        GKLocalPlayer.local.authenticateHandler = { [weak self] controller, error in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == token else { return }
                self.signIn = controller
                if controller != nil {
                    self.presentSignIn()
                } else if GKLocalPlayer.local.isAuthenticated {
                    self.resume()
                } else if let error = error as? GKError,
                    error.code == .communicationsFailure || error.code == .connectionTimeout
                {
                    self.fail("Couldn’t reach Game Center. Check your internet connection and try again.")
                } else {
                    self.fail(Self.failure(error) ?? "Sign in to Game Center in Settings, then try again.")
                }
            }
        }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, self.session == token else { return }
                self.tick()
            }
        }
        if GKLocalPlayer.local.isAuthenticated { resume() }
    }

    func setHosting(_ value: Bool) {
        guard session != nil, value != hosting else { return }
        cancelSearch()
        hosting = value
        nextSearch = .now
        tick()
    }

    func send(_ data: Data, to id: String) {
        guard !data.isEmpty, data.count <= Channel.maxPayload,
            let peer = channels.values.first(where: { $0.id == id }),
            let packet = peer.seal(data)
        else { return }
        transmit(packet, to: peer)
    }

    func resume() {
        guard let token = session else { return }
        let player = GKLocalPlayer.local
        guard player.isAuthenticated else {
            if identity != nil {
                fail("Sign back into the same Game Center account to rejoin.")
            } else {
                presentSignIn()
            }
            return
        }
        guard !player.isMultiplayerGamingRestricted else {
            fail("Multiplayer is restricted. Check Game Center permissions in Screen Time.")
            return
        }
        guard player.scopedIDsArePersistent(), !player.gamePlayerID.isEmpty else {
            fail("Game Center couldn’t verify your account. Check your sign-in in Settings and try again.")
            return
        }
        if let identity, identity.account != player.gamePlayerID {
            fail("The Game Center account changed. Sign in with the original account to rejoin.")
            return
        }
        let allowed = !player.isUnderage && !player.isPersonalizedCommunicationRestricted
        if identity == nil || allowed != canChat {
            do {
                let key = try RoomKey(account: player.gamePlayerID, code: code)
                identity = key
                canChat = allowed
                onIdentity?(key.id, allowed)
            } catch {
                fail("Couldn’t access your player key. Unlock this iPhone and try again.")
                return
            }
        }
        guard session == token else { return }
        if let match { for player in match.players { attach(player) } }
        nextSearch = .now
        tick()
    }

    func stop(flushing: Bool = false) {
        guard session != nil else { return }
        session = nil
        timer?.cancel()
        timer = nil
        monitor?.cancel()
        monitor = nil
        online = true
        GKLocalPlayer.local.authenticateHandler = nil
        if let signIn, signIn.presentingViewController != nil { signIn.dismiss(animated: true) }
        signIn = nil
        identity = nil
        nextSearch = .now
        backoff = 1
        status = ""
        closeMatch(flushing: flushing)
    }

    private func presentSignIn() {
        guard let signIn, signIn.presentingViewController == nil else { return }
        show("Sign in to Game Center to play.")
        guard
            var presenter = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })?.keyWindow?.rootViewController
        else { return }
        while let presented = presenter.presentedViewController { presenter = presented }
        guard !presenter.isBeingDismissed, presenter.viewIfLoaded?.window != nil else { return }
        presenter.present(signIn, animated: true)
    }

    // Six base-32 digits map one-to-one to groups, skipping Game Center's default group 1.
    private static func groupNumber(_ code: String) -> Int? {
        let digits = Array("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")
        guard code.utf8.count == 6 else { return nil }
        var value = 0
        for character in code {
            guard let digit = digits.firstIndex(of: character) else { return nil }
            value = value * 32 + digit
        }
        return value + 2
    }

    // MARK: - Match lifecycle

    private func tick() {
        guard session != nil else { return }
        if signIn != nil {
            presentSignIn()
            return
        }
        guard online else { return }
        let now = ContinuousClock.now
        guard identity != nil else {
            if GKLocalPlayer.local.isAuthenticated {
                resume()
            } else if now > deadline {
                fail("Game Center didn’t respond. Check your sign-in in Settings and try again.")
            }
            return
        }
        if match != nil {
            for peer in channels.values {
                if peer.id == nil {
                    transmit(peer.hello, to: peer)
                } else if peer.lastReceived + .seconds(20) < now {
                    channels[peer.player.gamePlayerID] = nil
                    attach(peer.player)
                } else if peer.lastSent + .seconds(6) < now, let proof = peer.seal(Data()) {
                    transmit(proof, to: peer)
                }
            }
            publish()
            if verified.isEmpty, lastPeer + .seconds(14) < now {
                retry()
                return
            }
        }
        if search != nil {
            if deadline < now {
                retry(keepingMatch: match != nil)
            } else if !hosting, match == nil, deadline < now + .seconds(45) {
                show("Still looking. Check the host’s room code.")
            }
            return
        }
        guard session != nil, nextSearch <= now else { return }
        if let match {
            // Give pending invitations time to connect, but don't let an
            // abandoned invitation prevent new players from joining forever.
            guard hosting, !verified.isEmpty, channels.count + 1 < Self.capacity,
                match.expectedPlayerCount == 0 || lastPeer + .seconds(20) < now
            else { return }
        }
        startSearch()
    }

    private func startSearch() {
        let request = GKMatchRequest()
        request.minPlayers = 2
        request.maxPlayers = Self.capacity
        request.playerGroup = group
        // All masks must OR to all ones. Joiners alone cannot form a room.
        // A former host can still meet a newly elected host after a partition.
        request.playerAttributes = hosting ? UInt32.max : 0x0000_FFFF
        let token = UUID()
        search = token
        deadline = .now + .seconds(75)
        if let match {
            GKMatchmaker.shared().addPlayers(to: match, matchRequest: request) { [weak self] error in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.search == token else { return }
                    self.search = nil
                    // A failed invitation should never disconnect the current players.
                    self.nextSearch = .now + .seconds(error == nil ? 10 : 20)
                }
            }
        } else {
            show(hosting ? "Waiting for players…" : "Looking for the host…")
            GKMatchmaker.shared().findMatch(for: request) { [weak self] found, error in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.search == token else {
                        found?.disconnect()
                        return
                    }
                    self.search = nil
                    guard let found else {
                        self.retry(error)
                        return
                    }
                    self.match = found
                    self.lastPeer = .now
                    found.delegate = self
                    self.show("Connecting to players…")
                    for player in found.players { self.attach(player) }
                }
            }
        }
    }

    private func cancelSearch() {
        let active = search != nil
        search = nil
        if let match, hosting {
            GKMatchmaker.shared().finishMatchmaking(for: match)
        } else if active {
            GKMatchmaker.shared().cancel()
        }
    }

    private func closeMatch(flushing: Bool = false) {
        cancelSearch()
        match?.delegate = nil
        if flushing, let departing = match {
            // Reliable sends are queued by GameKit. Detach all delegates now
            // but leave a short window for the final departure or handoff.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { departing.disconnect() }
        } else {
            match?.disconnect()
        }
        match = nil
        channels.removeAll()
        publish()
    }

    private func retry(_ error: Error? = nil, keepingMatch: Bool = false) {
        if let reason = Self.failure(error) {
            fail(reason)
            return
        }
        nextSearch = .now + .seconds(backoff)
        backoff = min(20, backoff * 2)
        if keepingMatch {
            cancelSearch()
        } else {
            closeMatch()
            show(online ? "Reconnecting to the room…" : "Waiting for internet…")
        }
    }

    private func show(_ message: String) {
        guard status != message else { return }
        status = message
        onStatus?(message)
    }

    private func fail(_ reason: String) {
        stop()
        onFailure?(reason)
    }

    private static func failure(_ error: Error?) -> String? {
        guard let error = error as? GKError else { return nil }
        switch error.code {
        case .notAuthenticated, .invalidCredentials, .notAuthorized:
            return "Check your Game Center sign-in in Settings, then try again."
        case .parentalControlsBlocked, .underage, .userDenied:
            return "Game Center is restricted. Check multiplayer permissions in Screen Time."
        case .gameUnrecognized, .notSupported, .appUnlisted, .invalidParameter, .matchRequestInvalid:
            return
                "Game Center can’t match this build (\(error.code.rawValue)). Check that everyone has the latest version."
        case .lockdownMode, .apiNotAvailable, .apiObsolete:
            return error.localizedDescription
        default:
            return nil
        }
    }

    // MARK: - Directed messages

    private func attach(_ player: GKPlayer) {
        guard let identity, channels[player.gamePlayerID] == nil, channels.count + 1 < Self.capacity else { return }
        let peer = Channel(player: player, key: identity)
        channels[player.gamePlayerID] = peer
        transmit(peer.hello, to: peer)
    }

    private func transmit(_ packet: Data, to peer: Channel) {
        guard let match, online else { return }
        do {
            try match.send(packet, to: [peer.player], dataMode: .reliable)
            peer.lastSent = .now
        } catch {
            // One dropped route needn't interrupt the rest of the match.
            show("Waiting for a player to reconnect…")
        }
    }

    private func receive(_ packet: Data, from playerID: String) {
        guard let peer = channels[playerID], let identity else { return }
        if packet.first == Channel.greeting {
            guard let changed = peer.establish(packet, key: identity, code: code) else { return }
            if changed {
                publish()
                transmit(peer.hello, to: peer)
            }
            if let proof = peer.seal(Data()) { transmit(proof, to: peer) }
        } else if let data = peer.open(packet), let id = peer.id {
            if let old = channels.values.first(where: { $0 !== peer && $0.id == id }) {
                channels[old.player.gamePlayerID] = nil
            }
            publish()
            if !data.isEmpty, verified.contains(id) { onData?(data, id) }
        }
    }

    private func publish() {
        let ids = Set(channels.values.compactMap(\.id))
        if !ids.isEmpty {
            backoff = 1
            if online { show("Connected") }
        }
        guard ids != verified else { return }
        lastPeer = .now
        verified = ids
        if ids.count + 1 == Self.capacity, hosting { cancelSearch() }
        if ids.isEmpty, match != nil, online { show("Restoring the connection…") }
        onPeers?(ids)
    }
}

extension GameLink: GKMatchDelegate {
    // Cross the queue with value identifiers only. Resolve the match and any
    // newly connected player on the main actor, dropping stale callbacks.
    private nonisolated func enqueue(
        for source: GKMatch, _ deliver: @escaping @MainActor @Sendable (GameLink, GKMatch) -> Void
    ) {
        let sourceID = ObjectIdentifier(source)
        DispatchQueue.main.async { [weak self] in
            guard let self, let current = self.match, ObjectIdentifier(current) == sourceID else { return }
            deliver(self, current)
        }
    }

    nonisolated func match(_ match: GKMatch, didReceive data: Data, fromRemotePlayer player: GKPlayer) {
        let sender = player.gamePlayerID
        enqueue(for: match) { link, _ in link.receive(data, from: sender) }
    }

    nonisolated func match(
        _ match: GKMatch, didReceive data: Data, forRecipient recipient: GKPlayer,
        fromRemotePlayer player: GKPlayer
    ) {
        let sender = player.gamePlayerID
        let destination = recipient.gamePlayerID
        enqueue(for: match) { link, _ in
            guard destination == link.identity?.account else { return }
            link.receive(data, from: sender)
        }
    }

    nonisolated func match(_ match: GKMatch, player: GKPlayer, didChange state: GKPlayerConnectionState) {
        let playerID = player.gamePlayerID
        enqueue(for: match) { link, current in
            switch state {
            case .connected:
                if let connected = current.players.first(where: { $0.gamePlayerID == playerID }) {
                    link.attach(connected)
                }
            case .disconnected:
                link.channels[playerID] = nil
                link.publish()
                link.nextSearch = .now
            case .unknown: break
            @unknown default: break
            }
        }
    }

    nonisolated func match(_ match: GKMatch, didFailWithError error: Error?) {
        enqueue(for: match) { link, _ in link.retry(error) }
    }

    nonisolated func match(_ match: GKMatch, shouldReinviteDisconnectedPlayer player: GKPlayer) -> Bool {
        true  // GameKit offers this for two-player matches. A timed rematch is the fallback.
    }
}

// GameKit's IDs for non-friends can change between matches. Bind a room identity
// to the authenticated local account and one secret held in this app's Keychain.
private struct RoomKey {
    let account: String
    let key: Curve25519.KeyAgreement.PrivateKey
    var id: String { Self.fingerprint(key.publicKey.rawRepresentation) }

    init(account: String, code: String) throws {
        self.account = account
        let secret = try Self.deviceSecret()
        let material = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: secret,
            info: Data("HideAndSeek/1/\(code)/\(account)".utf8), outputByteCount: 32)
        key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: material.withUnsafeBytes { Data($0) })
    }

    static func fingerprint(_ publicKey: Data) -> String {
        Data(SHA256.hash(data: publicKey)).base64EncodedString()
    }

    private static func deviceSecret() throws -> SymmetricKey {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "HideAndSeek.RoomKey",
            kSecAttrAccount as String: "device-v1",
        ]
        var result: CFTypeRef?
        var lookup = query
        lookup[kSecReturnData as String] = true
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        guard status == errSecItemNotFound else { throw KeyError.unavailable }
        let secret = SymmetricKey(size: .bits256)
        query[kSecValueData as String] = secret.withUnsafeBytes { Data($0) }
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw KeyError.unavailable }
        return secret
    }

    private enum KeyError: Error { case unavailable }
}

/// Each direction has a different key derived from both fresh greetings. An
/// encrypted empty packet proves possession before a peer can see any game data.
private final class Channel {
    static let maxPayload = 64 * 1024
    static let greeting: UInt8 = 1
    private static let message: UInt8 = 2
    let player: GKPlayer
    private(set) var hello: Data
    var lastSent = ContinuousClock.now
    private(set) var lastReceived = ContinuousClock.now
    private(set) var id: String?
    private var remote: Data?
    private var outgoing: SymmetricKey?
    private var incoming: SymmetricKey?
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init(player: GKPlayer, key: RoomKey) {
        self.player = player
        hello = Self.greet(key)
    }

    private static func greet(_ key: RoomKey) -> Data {
        let nonce = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        return Data([greeting]) + key.key.publicKey.rawRepresentation + nonce
    }

    /// A new challenge on an established route means one side reconnected.
    /// Keep its public key pinned and require fresh proof in both directions.
    func establish(_ packet: Data, key: RoomKey, code: String) -> Bool? {
        guard packet.count == hello.count else { return nil }
        if let remote {
            if remote == packet { return false }
            guard remote.prefix(33) == packet.prefix(33) else { return nil }
            if id != nil {
                hello = Self.greet(key)
                id = nil
                received = 0
            }
        }
        let bytes = packet.dropFirst().prefix(32)
        guard bytes != key.key.publicKey.rawRepresentation,
            let publicKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes),
            let shared = try? key.key.sharedSecretFromKeyAgreement(with: publicKey),
            shared.withUnsafeBytes({ $0.contains(where: { $0 != 0 }) })
        else { return nil }
        let context = Data("HideAndSeek/channel/1/\(code)".utf8)
        outgoing = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: hello + packet,
            sharedInfo: context, outputByteCount: 32)
        incoming = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: packet + hello,
            sharedInfo: context, outputByteCount: 32)
        remote = packet
        return true
    }

    func seal(_ data: Data) -> Data? {
        guard let outgoing else { return nil }
        sent += 1
        let counter = withUnsafeBytes(of: sent.bigEndian) { Data($0) }
        guard let box = try? ChaChaPoly.seal(counter + data, using: outgoing) else { return nil }
        return Data([Self.message]) + box.combined
    }

    func open(_ packet: Data) -> Data? {
        // One tag byte, 12 nonce bytes, 16 authentication bytes and an 8-byte sequence.
        guard packet.first == Self.message, (37...Self.maxPayload + 37).contains(packet.count),
            let incoming, let remote,
            let box = try? ChaChaPoly.SealedBox(combined: packet.dropFirst()),
            let body = try? ChaChaPoly.open(box, using: incoming)
        else { return nil }
        let counter = body.prefix(8).reduce(UInt64.zero) { ($0 << 8) | UInt64($1) }
        guard counter > received else { return nil }
        received = counter
        lastReceived = .now
        if id == nil { id = RoomKey.fingerprint(remote.dropFirst().prefix(32)) }
        return Data(body.dropFirst(8))
    }
}
