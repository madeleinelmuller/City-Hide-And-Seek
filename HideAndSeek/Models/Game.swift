import Foundation
import CoreLocation

enum GameState: String, Codable {
    case lobby
    case playing
    case finished
}

struct GameBoundary: Codable, Equatable {
    var coordinates: [CodableCoordinate]
    var centerLatitude: Double
    var centerLongitude: Double

    var center: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: centerLatitude, longitude: centerLongitude)
    }

    var radius: Double {
        guard !coordinates.isEmpty else { return 500 }
        let centerLoc = CLLocation(latitude: centerLatitude, longitude: centerLongitude)
        var maxDist: Double = 0
        for coord in coordinates {
            let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            let dist = centerLoc.distance(from: loc)
            if dist > maxDist { maxDist = dist }
        }
        return max(maxDist, 100)
    }

    var isDefined: Bool {
        coordinates.count >= 3
    }

    /// Returns whether a coordinate is inside (or on the edge of) this local
    /// play area. Games cover a small area, so treating latitude/longitude as
    /// a flat plane here is both accurate enough and much more dependable than
    /// relying on a map view to enforce the rule.
    func contains(_ coordinate: CLLocationCoordinate2D) -> Bool {
        guard isDefined, CLLocationCoordinate2DIsValid(coordinate) else { return false }

        let points = coordinates
        var isInside = false
        var previousIndex = points.count - 1

        for index in points.indices {
            let point = points[index]
            let previous = points[previousIndex]

            if isOnEdge(coordinate, from: previous, to: point) {
                return true
            }

            let crossesLatitude = (point.latitude > coordinate.latitude) !=
                (previous.latitude > coordinate.latitude)
            if crossesLatitude {
                let intersectionLongitude =
                    (previous.longitude - point.longitude) *
                    (coordinate.latitude - point.latitude) /
                    (previous.latitude - point.latitude) + point.longitude
                if coordinate.longitude < intersectionLongitude {
                    isInside.toggle()
                }
            }
            previousIndex = index
        }

        return isInside
    }

    private func isOnEdge(
        _ coordinate: CLLocationCoordinate2D,
        from start: CodableCoordinate,
        to end: CodableCoordinate
    ) -> Bool {
        let tolerance = 0.000_000_1
        let cross = (coordinate.longitude - start.longitude) * (end.latitude - start.latitude) -
            (coordinate.latitude - start.latitude) * (end.longitude - start.longitude)
        guard abs(cross) <= tolerance else { return false }

        return coordinate.latitude >= min(start.latitude, end.latitude) - tolerance &&
            coordinate.latitude <= max(start.latitude, end.latitude) + tolerance &&
            coordinate.longitude >= min(start.longitude, end.longitude) - tolerance &&
            coordinate.longitude <= max(start.longitude, end.longitude) + tolerance
    }

}

struct Game: Identifiable, Codable, Equatable {
    let id: UUID
    var hostId: UUID
    /// Increases whenever authority moves to another device. Epoch is compared
    /// before revision so delayed packets from an old host can never roll a
    /// recovered game backward.
    var hostEpoch: UInt64
    /// Monotonic host-authored state revision used to discard stale snapshots.
    var revision: UInt64
    var state: GameState
    var boundary: GameBoundary
    var players: [Player]
    var seekerCount: Int
    var timeLimit: TimeInterval
    var timeRemaining: TimeInterval
    var pingFrequency: TimeInterval
    var startedAt: Date?
    /// Absolute authoritative deadline. `timeRemaining` is only a display cache
    /// derived from this date, so background suspension cannot pause a round.
    var endsAt: Date?
    var endReason: String?
    var shareCode: String
    /// Host-authored moderation state survives migration and recovery so a
    /// removed device cannot immediately reclaim its roster slot.
    var blockedPlayerIds: [UUID]
    var blockedTransportIdentities: [String]
    /// Final-state delivery receipts. A host keeps the terminal snapshot
    /// recoverable until every remaining player has acknowledged it.
    var terminalAcknowledgedPlayerIds: [UUID]
    /// Highest host-assigned chat sequence. It is independent of channel
    /// visibility so a migrated host never reuses an unseen team's number.
    var lastChatSequence: UInt64
    /// Short host-side grace after the last receipt. If the app is terminated
    /// while its confirmation packet is in flight, relaunch can still answer
    /// a client's duplicate ACK instead of stranding that client.
    var terminalDeliveryCompletedAt: Date?

    init(
        id: UUID = UUID(),
        hostId: UUID,
        boundary: GameBoundary = GameBoundary(
            coordinates: [],
            centerLatitude: 37.7749,
            centerLongitude: -122.4194
        ),
        seekerCount: Int = 1,
        timeLimit: TimeInterval = 600,
        pingFrequency: TimeInterval = 15
    ) {
        self.id = id
        self.hostId = hostId
        self.hostEpoch = 0
        self.revision = 0
        self.state = .lobby
        self.boundary = boundary
        self.players = []
        self.seekerCount = seekerCount
        self.timeLimit = timeLimit
        self.timeRemaining = timeLimit
        self.pingFrequency = pingFrequency
        self.startedAt = nil
        self.endsAt = nil
        self.endReason = nil
        self.shareCode = Self.makeShareCode()
        self.blockedPlayerIds = []
        self.blockedTransportIdentities = []
        self.terminalAcknowledgedPlayerIds = []
        self.lastChatSequence = 0
        self.terminalDeliveryCompletedAt = nil
    }

    static func normalizedShareCode(_ value: String) -> String? {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard normalized.count == 6,
              normalized.unicodeScalars.allSatisfy({
                  ($0.value >= 48 && $0.value <= 57) || ($0.value >= 65 && $0.value <= 90)
              }) else { return nil }
        return normalized
    }

    private static func makeShareCode() -> String {
        // Avoid ambiguous glyphs (0/O and 1/I) while providing far more room
        // than a six-hex-character UUID prefix.
        let alphabet = Array("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")
        return String((0..<6).map { _ in alphabet.randomElement() ?? "A" })
    }

    private enum CodingKeys: String, CodingKey {
        case id, hostId, hostEpoch, revision, state, boundary, players
        case seekerCount, timeLimit, timeRemaining, pingFrequency
        case startedAt, endsAt, endReason, shareCode
        case blockedPlayerIds, blockedTransportIdentities
        case terminalAcknowledgedPlayerIds
        case lastChatSequence
        case terminalDeliveryCompletedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(UUID.self, forKey: .id)
        self.id = id
        self.hostId = try container.decode(UUID.self, forKey: .hostId)
        self.hostEpoch = try container.decodeIfPresent(UInt64.self, forKey: .hostEpoch) ?? 0
        self.revision = try container.decodeIfPresent(UInt64.self, forKey: .revision) ?? 0
        self.state = try container.decode(GameState.self, forKey: .state)
        self.boundary = try container.decode(GameBoundary.self, forKey: .boundary)
        self.players = try container.decode([Player].self, forKey: .players)
        self.seekerCount = try container.decode(Int.self, forKey: .seekerCount)
        self.timeLimit = try container.decode(TimeInterval.self, forKey: .timeLimit)
        self.timeRemaining = try container.decode(TimeInterval.self, forKey: .timeRemaining)
        self.pingFrequency = try container.decode(TimeInterval.self, forKey: .pingFrequency)
        self.startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt)
        self.endsAt = try container.decodeIfPresent(Date.self, forKey: .endsAt)
        self.endReason = try container.decodeIfPresent(String.self, forKey: .endReason)
        let decodedCode = try container.decodeIfPresent(String.self, forKey: .shareCode) ?? ""
        self.shareCode = Self.normalizedShareCode(decodedCode) ?? Self.makeShareCode()
        self.blockedPlayerIds = try container.decodeIfPresent([UUID].self, forKey: .blockedPlayerIds) ?? []
        self.blockedTransportIdentities = try container.decodeIfPresent(
            [String].self,
            forKey: .blockedTransportIdentities
        ) ?? []
        self.terminalAcknowledgedPlayerIds = try container.decodeIfPresent(
            [UUID].self,
            forKey: .terminalAcknowledgedPlayerIds
        ) ?? []
        self.lastChatSequence = try container.decodeIfPresent(UInt64.self, forKey: .lastChatSequence) ?? 0
        self.terminalDeliveryCompletedAt = try container.decodeIfPresent(
            Date.self,
            forKey: .terminalDeliveryCompletedAt
        )
    }
}

extension Game {
    var pendingTerminalPlayerIds: [UUID] {
        guard state == .finished else { return [] }
        let acknowledged = Set(terminalAcknowledgedPlayerIds)
        return players.map(\.id).filter { !acknowledged.contains($0) }
    }

    func needsTerminalRecovery(for playerId: UUID) -> Bool {
        guard state == .finished else { return false }
        if playerId == hostId {
            if !pendingTerminalPlayerIds.isEmpty { return true }
            // `nil` is the tiny transition between recording the last ACK and
            // stamping completion; retain rather than deleting in that window.
            guard let completedAt = terminalDeliveryCompletedAt else { return true }
            return completedAt.addingTimeInterval(60) > Date()
        }
        return !terminalAcknowledgedPlayerIds.contains(playerId)
    }

    /// Removes active opponents' locations from a snapshot sent to a player.
    /// The host retains the authoritative game, while each client receives
    /// only locations that its map is allowed to display.
    func redacted(for player: Player) -> Game {
        var redacted = self
        for index in redacted.players.indices {
            let candidate = redacted.players[index]
            let isActiveOpponent = candidate.id != player.id &&
                candidate.role != player.role &&
                !candidate.isFound
            if isActiveOpponent {
                redacted.players[index].lastKnownLocation = nil
                redacted.players[index].locationUpdatedAt = nil
            }
        }
        return redacted
    }
}
