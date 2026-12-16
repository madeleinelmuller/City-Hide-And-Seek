#if canImport(CryptoKit)
    import CryptoKit
    import Foundation

    // GameKit's IDs for non-friends can change between matches. Bind a room identity
    // to the authenticated local account and one secret held in this app's Keychain.
    struct RoomKey {
        let account: String
        fileprivate let context: Data
        fileprivate let privateKey: Curve25519.KeyAgreement.PrivateKey
        var id: String { Self.fingerprint(privateKey.publicKey.rawRepresentation) }

        init(account: String, code: String, secret: SymmetricKey) throws {
            self.account = account
            context = Data("HideAndSeek/channel/1/\(code)".utf8)
            let material = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: secret,
                info: Data("HideAndSeek/1/\(code)/\(account)".utf8), outputByteCount: 32)
            privateKey = try Curve25519.KeyAgreement.PrivateKey(
                rawRepresentation: material.withUnsafeBytes { Data($0) })
        }

        fileprivate static func fingerprint(_ publicKey: Data) -> String {
            Data(SHA256.hash(data: publicKey)).base64EncodedString()
        }
    }

    /// Each direction has a different key derived from both fresh greetings. An
    /// encrypted empty packet proves possession before a peer can see any game data.
    class PeerChannel {
        static let maxPayload = 64 * 1024
        static let greeting: UInt8 = 1
        private static let message: UInt8 = 2

        private let key: RoomKey
        private(set) var hello: Data
        private(set) var lastReceived = ContinuousClock.now
        private(set) var id: String?
        private var remote: Data?
        private var outgoing: SymmetricKey?
        private var incoming: SymmetricKey?
        private var sent: UInt64 = 0
        private var received: UInt64 = 0

        init(key: RoomKey) {
            self.key = key
            hello = Self.greet(key)
        }

        private static func greet(_ key: RoomKey) -> Data {
            let nonce = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
            return Data([greeting]) + key.privateKey.publicKey.rawRepresentation + nonce
        }

        /// A new challenge on an established route means one side reconnected.
        /// Keep its public key pinned and require fresh proof in both directions.
        func establish(_ packet: Data) -> Bool? {
            guard packet.first == Self.greeting, packet.count == hello.count else { return nil }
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
            guard bytes != key.privateKey.publicKey.rawRepresentation,
                let publicKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes),
                let shared = try? key.privateKey.sharedSecretFromKeyAgreement(with: publicKey),
                shared.withUnsafeBytes({ $0.contains(where: { $0 != 0 }) })
            else { return nil }
            outgoing = shared.hkdfDerivedSymmetricKey(
                using: SHA256.self, salt: hello + packet,
                sharedInfo: key.context, outputByteCount: 32)
            incoming = shared.hkdfDerivedSymmetricKey(
                using: SHA256.self, salt: packet + hello,
                sharedInfo: key.context, outputByteCount: 32)
            remote = packet
            return true
        }

        func seal(_ data: Data) -> Data? {
            guard data.count <= Self.maxPayload, let outgoing else { return nil }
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
#endif
