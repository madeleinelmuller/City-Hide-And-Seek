import Foundation

enum ChatChannel: String, Codable, CaseIterable, Identifiable {
    case everyone = "Everyone"
    case seekers = "Seekers"
    case hiders = "Hiders"

    var id: String { rawValue }

    var systemName: String {
        switch self {
        case .everyone: return "person.3.fill"
        case .seekers: return "eye.fill"
        case .hiders: return "eye.slash.fill"
        }
    }
}

struct Message: Identifiable, Codable, Equatable {
    static let maximumLength = 500

    static func sanitizedText(_ value: String) -> String {
        let filtered = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return String(
            String(String.UnicodeScalarView(filtered))
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(maximumLength)
        )
    }

    /// Conservative on-device gate for severe profanity and slurs. The host
    /// repeats this check, so a modified client cannot bypass it. Token-level
    /// matching avoids accidental substring blocks in ordinary words.
    static func containsObjectionableContent(_ value: String) -> Bool {
        let substitutions: [Character: Character] = [
            "0": "o", "1": "i", "3": "e", "4": "a", "5": "s", "7": "t"
        ]
        let normalized = value.lowercased().map { substitutions[$0] ?? $0 }
        let tokens = String(normalized)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let blocked: Set<String> = [
            "bitch", "cunt", "fag", "faggot", "fuck", "fucker", "fucking",
            "kike", "nigga", "nigger", "retard", "shit", "spic", "whore"
        ]
        return tokens.contains { blocked.contains($0) }
    }
    let id: UUID
    let senderId: UUID
    let senderName: String
    let channel: ChatChannel
    let text: String
    let timestamp: Date
    /// Assigned by the authoritative host. It gives history/replayed messages a
    /// stable order even when device clocks disagree. Zero means "not assigned".
    let sequence: UInt64

    init(
        id: UUID = UUID(),
        senderId: UUID,
        senderName: String,
        channel: ChatChannel,
        text: String,
        timestamp: Date = Date(),
        sequence: UInt64 = 0
    ) {
        self.id = id
        self.senderId = senderId
        self.senderName = PlayerName.sanitized(senderName)
        self.channel = channel
        self.text = Self.sanitizedText(text)
        self.timestamp = timestamp
        self.sequence = sequence
    }

    private enum CodingKeys: String, CodingKey {
        case id, senderId, senderName, channel, text, timestamp, sequence
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            senderId: try container.decode(UUID.self, forKey: .senderId),
            senderName: try container.decode(String.self, forKey: .senderName),
            channel: try container.decode(ChatChannel.self, forKey: .channel),
            text: try container.decode(String.self, forKey: .text),
            timestamp: try container.decode(Date.self, forKey: .timestamp),
            sequence: try container.decodeIfPresent(UInt64.self, forKey: .sequence) ?? 0
        )
    }
}

/// A bounded in-room safety report delivered to the current authoritative
/// host. Reporting also blocks the sender locally, so protection is immediate
/// even if the host is temporarily offline.
struct PlayerReport: Identifiable, Codable, Equatable {
    static let maximumExcerptLength = 160

    let id: UUID
    let reporterId: UUID
    let reportedPlayerId: UUID
    let messageId: UUID?
    let excerpt: String
    let createdAt: Date

    init(
        id: UUID = UUID(),
        reporterId: UUID,
        reportedPlayerId: UUID,
        messageId: UUID? = nil,
        excerpt: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.reporterId = reporterId
        self.reportedPlayerId = reportedPlayerId
        self.messageId = messageId
        self.excerpt = String(Message.sanitizedText(excerpt).prefix(Self.maximumExcerptLength))
        self.createdAt = createdAt
    }
}
