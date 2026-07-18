import Combine
import Foundation
import UIKit

/// The side of a share-code match this device is trying to fill.
///
/// Game Center's classic matchmaking attributes use complementary bit masks,
/// so a match cannot complete without at least one host and one joiner.
enum TransportRole: String, Codable, Sendable {
    case host
    case joiner
}

enum TransportDelivery: Sendable {
    case reliable
    case unreliable
}

enum TransportConnectionState: Equatable, Sendable {
    case idle
    case authenticating
    case awaitingAuthentication
    case matchmaking(attempt: Int)
    case connected
    case reconnecting(attempt: Int)
    case failed(message: String)
}

/// A transport identity. Game Center implementations use the scoped
/// `gamePlayerID`; local-network implementations may use their own stable ID.
struct TransportPeer: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let isLocal: Bool
}

struct TransportInbound {
    let sender: TransportPeer
    /// Role stamped by the transport implementation from its current
    /// matchmaking intent. Gameplay uses this to reject authority packets
    /// sent by a joiner before binding an initial host.
    let senderRole: TransportRole
    let message: NetworkMessage
}

/// Transport-neutral realtime networking for an internet match.
///
/// Game Center is the internet implementation used by this app. It is an Apple
/// service and requires no paid or developer-operated backend. Reliable sends
/// made while temporarily offline are retained by the implementation in a
/// bounded outbox; ephemeral location/proximity sends are intentionally dropped.
@MainActor
protocol RealtimeTransport: AnyObject {
    var connectionState: CurrentValueSubject<TransportConnectionState, Never> { get }
    var connectionStatus: CurrentValueSubject<String?, Never> { get }
    var incoming: PassthroughSubject<TransportInbound, Never> { get }
    var peers: CurrentValueSubject<[TransportPeer], Never> { get }
    var localPeer: CurrentValueSubject<TransportPeer?, Never> { get }
    var isConnected: CurrentValueSubject<Bool, Never> { get }
    var peerConnected: PassthroughSubject<TransportPeer, Never> { get }
    var peerDisconnected: PassthroughSubject<TransportPeer, Never> { get }

    /// Non-nil when Game Center needs the app to present system sign-in UI.
    /// Send `nil` by dismissing the presentation when authentication completes.
    var authenticationViewController: CurrentValueSubject<UIViewController?, Never> { get }

    /// False when parental/account restrictions prohibit personalized chat.
    var allowsPersonalizedCommunication: CurrentValueSubject<Bool, Never> { get }

    /// Number of reliable messages waiting for a usable connection/recipient.
    var queuedReliableMessageCount: CurrentValueSubject<Int, Never> { get }

    func connect(shareCode: String, displayName: String, role: TransportRole)
    /// Changes matchmaking responsibility after an in-game host migration
    /// without replacing the current match or discarding the reliable outbox.
    func updateRole(_ role: TransportRole)
    /// Stops advertising the room after every participant has received the
    /// terminal result. The current match may remain alive until teardown.
    func finishSessionDiscovery()
    func disconnect()

    /// Re-establish the current connection intent while retaining reliable
    /// queued messages. Does nothing before an initial `connect` call.
    func reconnect()
    func retryNow()

    /// Call from app lifecycle handling. Implementations may also observe the
    /// foreground notification themselves; this hook keeps behavior testable.
    func applicationDidBecomeActive()

    func send(_ message: NetworkMessage, delivery: TransportDelivery)
    func send(_ message: NetworkMessage, to peer: TransportPeer, delivery: TransportDelivery)
    func send(_ message: NetworkMessage, to peers: [TransportPeer], delivery: TransportDelivery)
}

extension RealtimeTransport {
    func send(_ message: NetworkMessage) {
        send(message, delivery: .reliable)
    }

    func send(_ message: NetworkMessage, to peer: TransportPeer) {
        send(message, to: peer, delivery: .reliable)
    }

    func send(_ message: NetworkMessage, to peers: [TransportPeer]) {
        send(message, to: peers, delivery: .reliable)
    }

    func retryNow() {
        reconnect()
    }
}
