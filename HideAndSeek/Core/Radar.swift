import Foundation

struct Fix: Codable, Equatable, Sendable {
    let point: Point
    let accuracy: Double
    let time: Date

    func usable(at now: Date) -> Bool {
        point.isValid && (0...50).contains(accuracy) && (-5...20).contains(now.timeIntervalSince(time))
    }
}

// The only participant location data sent downstream. The public room, its
// recovery file and the chat history never hold a device fix.
struct Radar: Codable, Equatable, Sendable {
    var allies: [String: Fix] = [:]
    var ranges: [String: Int] = [:]
    var pingAt: Date?
    var sampledAt: Date?

    mutating func refresh(for viewer: Player, room: Room, fixes: [String: Fix], at now: Date) {
        guard room.active, viewer.foundAt == nil, viewer.online else {
            self = Radar()
            return
        }
        sampledAt = now
        let current = room.players.filter { $0.foundAt == nil && $0.online && $0.id != viewer.id }
        allies.removeAll()
        ranges = ranges.filter { key, _ in current.contains { $0.id == key && $0.team != viewer.team } }
        for friend in current where friend.team == viewer.team {
            if let fix = fixes[friend.id], fix.usable(at: now) { allies[friend.id] = fix }
        }
        guard room.phase(at: now) == .seek else {
            ranges.removeAll()
            pingAt = nil
            return
        }
        if let pingAt, now.timeIntervalSince(pingAt) < Double(room.rules.ping) { return }
        guard let mine = fixes[viewer.id], mine.usable(at: now) else {
            ranges.removeAll()
            return
        }
        ranges.removeAll()
        for opponent in current where opponent.team != viewer.team {
            guard let fix = fixes[opponent.id], fix.usable(at: now) else { continue }
            let meters = mine.point.distance(to: fix.point)
            ranges[opponent.id] = max(10, Int((meters / 10).rounded()) * 10)
        }
        // A late first fix must not consume the only clue of a short round.
        if !ranges.isEmpty { pingAt = now }
    }
}
