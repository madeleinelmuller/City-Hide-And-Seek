import Foundation

/// All peer-to-peer traffic flows through this single envelope so the
/// receiving side can route on a single switch.
///
/// Wire format: JSON with a `type` tag + payload. We hand-roll the
/// Codable impl so adding a new case is a one-line enum edit plus one
/// new case in encode/decode.
enum NetworkMessage: Codable {
    /// Full game snapshot from host → all clients. Sent on join and
    /// whenever authoritative state changes (role assignment, start,
    /// boundary update, player found, end).
    case gameSnapshot(Game)

    /// Peer announces itself to the host (client → host on join, before
    /// the host responds with a gameSnapshot).
    case hello(Player)

    /// Peer's live location. Sent on each ping. Unreliable delivery.
    case location(playerId: UUID, coordinate: CodableCoordinate)

    /// A privacy-preserving distance update from the host. A player receives
    /// distances to active opponents, never their coordinates.
    case proximity(revision: UInt64, readings: [ProximityReading])

    /// Chat message. Reliable. Host relays to all peers so everyone sees
    /// the same thread regardless of who sent it.
    case chat(Message)

    /// Bounded, recipient-filtered history sent after join or reconnect.
    case chatHistory([Message])

    /// Host ends the game (from settings, or because time/rules expired).
    case endGame(reason: String)

    /// Host kicks a player.
    case kicked(playerId: UUID)

    /// An intentional departure. Unlike a transport drop, this removes the
    /// player from the authoritative roster instead of marking them offline.
    case leaveGame(playerId: UUID)

    /// Host marks a hider as found (propagated so everyone updates).
    case playerFound(playerId: UUID)

    /// A seeker asks the authoritative host to mark a hider as found. The host
    /// validates the sender's peer identity and role before applying it.
    case foundClaim(playerId: UUID)

    /// Announces a deterministic authority handoff after the prior host drops.
    case hostTransfer(hostId: UUID, hostEpoch: UInt64, revision: UInt64)

    /// Atomic, full-state delegation from the authenticated current host to
    /// the named successor. It is sent only to that successor, which adopts
    /// authority before the unredacted state can reach presentation code.
    case authorityHandoff(game: Game, departingPlayerId: UUID)

    /// Client confirms that it received and presented the terminal result.
    /// The host retains a durable tombstone until all remaining players ack.
    case terminalAck(gameId: UUID)

    /// In-room abuse report routed to the authenticated current host.
    case playerReport(PlayerReport)

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case type
        case game, gameId, player, playerId, coordinate, readings, message, messages, report, reason
        case revision, hostId, hostEpoch
    }

    private enum Kind: String, Codable {
        case gameSnapshot, hello, location, proximity, chat, chatHistory
        case endGame, kicked, leaveGame, playerFound, foundClaim, hostTransfer, authorityHandoff
        case terminalAck
        case playerReport
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .gameSnapshot(let game):
            try c.encode(Kind.gameSnapshot, forKey: .type)
            try c.encode(game, forKey: .game)
        case .hello(let player):
            try c.encode(Kind.hello, forKey: .type)
            try c.encode(player, forKey: .player)
        case .location(let id, let coord):
            try c.encode(Kind.location, forKey: .type)
            try c.encode(id, forKey: .playerId)
            try c.encode(coord, forKey: .coordinate)
        case .proximity(let revision, let readings):
            try c.encode(Kind.proximity, forKey: .type)
            try c.encode(revision, forKey: .revision)
            try c.encode(readings, forKey: .readings)
        case .chat(let msg):
            try c.encode(Kind.chat, forKey: .type)
            try c.encode(msg, forKey: .message)
        case .chatHistory(let messages):
            try c.encode(Kind.chatHistory, forKey: .type)
            try c.encode(messages, forKey: .messages)
        case .endGame(let reason):
            try c.encode(Kind.endGame, forKey: .type)
            try c.encode(reason, forKey: .reason)
        case .kicked(let id):
            try c.encode(Kind.kicked, forKey: .type)
            try c.encode(id, forKey: .playerId)
        case .leaveGame(let id):
            try c.encode(Kind.leaveGame, forKey: .type)
            try c.encode(id, forKey: .playerId)
        case .playerFound(let id):
            try c.encode(Kind.playerFound, forKey: .type)
            try c.encode(id, forKey: .playerId)
        case .foundClaim(let id):
            try c.encode(Kind.foundClaim, forKey: .type)
            try c.encode(id, forKey: .playerId)
        case .hostTransfer(let hostId, let hostEpoch, let revision):
            try c.encode(Kind.hostTransfer, forKey: .type)
            try c.encode(hostId, forKey: .hostId)
            try c.encode(hostEpoch, forKey: .hostEpoch)
            try c.encode(revision, forKey: .revision)
        case .authorityHandoff(let game, let departingPlayerId):
            try c.encode(Kind.authorityHandoff, forKey: .type)
            try c.encode(game, forKey: .game)
            try c.encode(departingPlayerId, forKey: .playerId)
        case .terminalAck(let gameId):
            try c.encode(Kind.terminalAck, forKey: .type)
            try c.encode(gameId, forKey: .gameId)
        case .playerReport(let report):
            try c.encode(Kind.playerReport, forKey: .type)
            try c.encode(report, forKey: .report)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .type)
        switch kind {
        case .gameSnapshot:
            self = .gameSnapshot(try c.decode(Game.self, forKey: .game))
        case .hello:
            self = .hello(try c.decode(Player.self, forKey: .player))
        case .location:
            self = .location(
                playerId: try c.decode(UUID.self, forKey: .playerId),
                coordinate: try c.decode(CodableCoordinate.self, forKey: .coordinate)
            )
        case .proximity:
            self = .proximity(
                revision: try c.decodeIfPresent(UInt64.self, forKey: .revision) ?? 0,
                readings: try c.decode([ProximityReading].self, forKey: .readings)
            )
        case .chat:
            self = .chat(try c.decode(Message.self, forKey: .message))
        case .chatHistory:
            self = .chatHistory(try c.decode([Message].self, forKey: .messages))
        case .endGame:
            self = .endGame(reason: try c.decode(String.self, forKey: .reason))
        case .kicked:
            self = .kicked(playerId: try c.decode(UUID.self, forKey: .playerId))
        case .leaveGame:
            self = .leaveGame(playerId: try c.decode(UUID.self, forKey: .playerId))
        case .playerFound:
            self = .playerFound(playerId: try c.decode(UUID.self, forKey: .playerId))
        case .foundClaim:
            self = .foundClaim(playerId: try c.decode(UUID.self, forKey: .playerId))
        case .hostTransfer:
            self = .hostTransfer(
                hostId: try c.decode(UUID.self, forKey: .hostId),
                hostEpoch: try c.decode(UInt64.self, forKey: .hostEpoch),
                revision: try c.decode(UInt64.self, forKey: .revision)
            )
        case .authorityHandoff:
            self = .authorityHandoff(
                game: try c.decode(Game.self, forKey: .game),
                departingPlayerId: try c.decode(UUID.self, forKey: .playerId)
            )
        case .terminalAck:
            self = .terminalAck(gameId: try c.decode(UUID.self, forKey: .gameId))
        case .playerReport:
            self = .playerReport(try c.decode(PlayerReport.self, forKey: .report))
        }
    }
}

struct ProximityReading: Codable, Equatable {
    let playerId: UUID
    let distance: Double
}
