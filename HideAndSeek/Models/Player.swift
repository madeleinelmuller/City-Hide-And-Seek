import Foundation
import CoreLocation

enum PlayerRole: String, Codable, CaseIterable {
    case seeker
    case hider
}

enum PlayerName {
    static let maximumLength = 24

    static func sanitized(_ value: String, fallback: String = "Player") -> String {
        let filtered = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let trimmed = String(String.UnicodeScalarView(filtered))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : String(trimmed.prefix(maximumLength))
    }
}

struct Player: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var role: PlayerRole
    var isHost: Bool
    var lastKnownLocation: CodableCoordinate?
    var locationUpdatedAt: Date?
    var isFound: Bool
    var foundAt: Date?
    /// Presence is deliberately separate from roster membership. A brief
    /// network interruption must not erase a player's role, score, or last
    /// known location while the transport reconnects.
    var isConnected: Bool
    var lastSeen: Date?
    /// Mirrors the local Game Center communication restriction. The host uses
    /// it to keep personalized chat/history off restricted devices entirely.
    var allowsCommunication: Bool
    /// Stable, Game Center-scoped transport identity bound by the host. This
    /// prevents another matched device from claiming an offline roster UUID
    /// during reconnect or after process recovery.
    var transportIdentity: String?

    init(
        id: UUID = UUID(),
        name: String,
        role: PlayerRole = .hider,
        isHost: Bool = false,
        lastKnownLocation: CodableCoordinate? = nil,
        locationUpdatedAt: Date? = nil,
        isFound: Bool = false,
        foundAt: Date? = nil,
        isConnected: Bool = true,
        lastSeen: Date? = Date(),
        allowsCommunication: Bool = true,
        transportIdentity: String? = nil
    ) {
        self.id = id
        self.name = PlayerName.sanitized(name)
        self.role = role
        self.isHost = isHost
        self.lastKnownLocation = lastKnownLocation
        self.locationUpdatedAt = locationUpdatedAt
        self.isFound = isFound
        self.foundAt = foundAt
        self.isConnected = isConnected
        self.lastSeen = lastSeen
        self.allowsCommunication = allowsCommunication
        self.transportIdentity = transportIdentity
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, role, isHost, lastKnownLocation, locationUpdatedAt
        case isFound, foundAt, isConnected, lastSeen, allowsCommunication, transportIdentity
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),
            role: try container.decode(PlayerRole.self, forKey: .role),
            isHost: try container.decode(Bool.self, forKey: .isHost),
            lastKnownLocation: try container.decodeIfPresent(CodableCoordinate.self, forKey: .lastKnownLocation),
            locationUpdatedAt: try container.decodeIfPresent(Date.self, forKey: .locationUpdatedAt),
            isFound: try container.decodeIfPresent(Bool.self, forKey: .isFound) ?? false,
            foundAt: try container.decodeIfPresent(Date.self, forKey: .foundAt),
            isConnected: try container.decodeIfPresent(Bool.self, forKey: .isConnected) ?? true,
            lastSeen: try container.decodeIfPresent(Date.self, forKey: .lastSeen),
            allowsCommunication: try container.decodeIfPresent(Bool.self, forKey: .allowsCommunication) ?? true,
            transportIdentity: try container.decodeIfPresent(String.self, forKey: .transportIdentity)
        )
    }
}

struct CodableCoordinate: Codable, Equatable {
    var latitude: Double
    var longitude: Double

    var clCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    init(_ coordinate: CLLocationCoordinate2D) {
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
    }
}
