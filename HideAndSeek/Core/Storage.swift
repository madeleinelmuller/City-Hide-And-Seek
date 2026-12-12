import Foundation

struct SavePoint: Codable, Sendable {
    let me: String
    let room: Room
    let blocked: Set<String>
    let savedAt: Date

    func usable(at now: Date) -> Bool {
        guard room.valid(for: me), savedAt.timeIntervalSince(now) <= 60 else { return false }
        if let deadline = room.endsAt { return now.timeIntervalSince(deadline) < 30 * 60 }
        return now.timeIntervalSince(savedAt) < 6 * 3600
    }
}

enum Wire {
    static func encode(_ packet: Packet) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(packet)
        guard data.count <= 65_536 else { throw Failure.tooLarge }
        return data
    }

    static func decode(_ data: Data) -> Packet? {
        guard data.count <= 65_536, data.starts(with: "bplist00".utf8) else { return nil }
        return try? PropertyListDecoder().decode(Packet.self, from: data)
    }

    enum Failure: Error { case tooLarge }
}
