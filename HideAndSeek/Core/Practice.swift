import Foundation

/// A local host with three simulated players. The caller supplies the clock, just
/// like a live room. No location permission, timers or network session required.
struct Practice {
    private(set) var room: Room
    private(set) var radar = Radar()
    private(set) var fix: Fix?
    private var announcedRound = 0

    init(name: String, now: Date) {
        let clean = Player.clean(name)
        let hostName = clean.isEmpty || clean.utf8.count > 96 ? "Player" : clean
        room = Room(code: "PARK42", owner: "me", name: hostName, canChat: true)
        let names = ["Scout", "Pip", "Clover", "Mochi"].filter { $0.lowercased() != hostName.lowercased() }
        for (index, name) in names.prefix(3).enumerated() {
            _ = room.admit("bot-\(index)", name: name, canChat: true)
        }
        _ = room.apply(.team("bot-0", .seeker), from: "me", at: now)
        room.rules = Rules(minutes: 1, headStart: 10, ping: 5)
        // The Great Lawn in Central Park.
        room.zone = .circle(center: Point(latitude: 40.7812, longitude: -73.9665), radius: 100)
        _ = room.apply(.post("Ready when you are!", teamOnly: false), from: "bot-0", at: now)
        tick(now: now)
    }

    mutating func submit(_ action: Action, now: Date) -> String? {
        let problem = room.apply(action, from: "me", at: now)
        if problem == nil, action == .start, let me = room.player("me"),
            let ally = room.players.first(where: { $0.id != me.id && $0.team == me.team })
        {
            let message = me.team == .seeker ? "I’ll check the east side." : "Let’s split up!"
            _ = room.apply(.post(message, teamOnly: true), from: ally.id, at: now)
        }
        tick(now: now)
        return problem
    }

    mutating func tick(now: Date) {
        room.expire(at: now)
        guard room.outcome == nil, let zone = room.zone, let me = room.player("me") else {
            radar = Radar()
            fix = nil
            return
        }

        if !room.active {
            // Lobby edits and rematches reset readiness in Room.
            for bot in room.players where bot.id != me.id && !bot.ready {
                _ = room.apply(.ready(true), from: bot.id, at: now)
            }
            radar = Radar()
            fix = Fix(point: zone.home, accuracy: 5, time: now)
            return
        }

        let elapsed = now.timeIntervalSince(room.searchAt ?? now)
        var fixes: [String: Fix] = [:]
        for (index, player) in room.players.enumerated() {
            let headStart = player.team == .hider ? Double(room.rules.headStart) : 0
            let seconds = max(0, elapsed + headStart)
            let edge = zone.points[index * zone.points.count / room.players.count]
            let reach = player.team == .hider ? 0.63 : 0.20
            let fraction = reach + 0.17 * sin(seconds / 10 + Double(index) * .pi / 2)
            let point = zone.walk(from: zone.home, toward: edge, fraction: fraction)
            fixes[player.id] = Fix(point: point, accuracy: 5, time: now)
        }

        if elapsed >= 3, announcedRound != room.round,
            let opponent = room.players.first(where: { $0.team != me.team && $0.foundAt == nil })
        {
            announcedRound = room.round
            let text = me.team == .hider ? "Here we come!" : "Bet you can’t find me 👀"
            _ = room.apply(.post(text, teamOnly: false), from: opponent.id, at: now)
        }

        // Let a human seeker make every call. In the reverse role, demonstrate a
        // pursuit by moving a seeker toward each hiding spot in turn.
        if me.team == .hider, let seeker = room.seekers.first {
            pursue(me, with: seeker, in: zone, fixes: &fixes, elapsed: elapsed, now: now)
        }
        fix = room.active ? fixes[me.id] : nil
        radar.refresh(for: me, room: room, fixes: fixes, at: now)
    }

    private mutating func pursue(
        _ me: Player, with seeker: Player, in zone: Zone, fixes: inout [String: Fix],
        elapsed: TimeInterval, now: Date
    ) {
        let allies = room.players.filter { $0.team == .hider && $0.id != me.id }
        let duration = Double(room.rules.minutes * 60)
        var origin = zone.home
        var departure = 0.0
        for (index, target) in (allies + [me]).enumerated() {
            guard let destination = fixes[target.id]?.point else { continue }
            // The player can run out the clock. Extending gives the seeker time
            // to finish the last leg of the chase.
            let arrival = duration * (target.id == me.id ? 1.25 : Double(index + 1) / 3)
            if elapsed < arrival {
                let fraction = max(0, elapsed - departure) / (arrival - departure)
                let point = zone.walk(from: origin, toward: destination, fraction: fraction)
                fixes[seeker.id] = Fix(point: point, accuracy: 5, time: now)
                break
            }
            if target.foundAt == nil {
                _ = room.apply(.catchPlayer(target.id), from: seeker.id, at: now)
            }
            departure = arrival
            origin = destination
        }
    }
}

extension Zone {
    fileprivate var home: Point { contains(center) ? center : points[0] }

    /// Linear interpolation is sufficient for these short park paths. Fall back
    /// to the last valid endpoint if a custom zone curves around an obstacle.
    fileprivate func walk(from start: Point, toward end: Point, fraction: Double) -> Point {
        let point = Point(
            latitude: start.latitude + (end.latitude - start.latitude) * fraction,
            longitude: start.longitude + (end.longitude - start.longitude) * fraction
        )
        return contains(point) ? point : start
    }
}
