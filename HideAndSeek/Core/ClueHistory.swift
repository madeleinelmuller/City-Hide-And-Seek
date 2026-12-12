import Foundation

/// One comparison between consecutive, already rounded clues. This data is
/// local to a single round and never enters a save file or a network packet.
struct ClueHistory: Equatable, Sendable {
    private(set) var previous: [String: Int] = [:]
    private(set) var latest: [String: Int] = [:]
    private var lastPing: Date?

    mutating func observe(_ radar: Radar, interval: Int, now: Date) {
        guard let ping = radar.pingAt, (-5...Double(interval + 5)).contains(now.timeIntervalSince(ping)) else {
            self = Self()
            return
        }
        guard ping >= (lastPing ?? .distantPast) else { return }
        // Practice can move between pings. Compare consecutive positions then,
        // but don't throw away the trend on an ordinary ally-only map update.
        guard lastPing != ping || latest != radar.ranges else { return }
        if let lastPing, ping.timeIntervalSince(lastPing) <= Double(interval + 5) {
            previous = latest.filter { radar.ranges[$0.key] != nil }
        } else {
            previous.removeAll()
        }
        lastPing = ping
        latest = radar.ranges
    }

    func change(for id: String) -> Int? {
        guard let before = previous[id], let after = latest[id] else { return nil }
        return after - before
    }
}
