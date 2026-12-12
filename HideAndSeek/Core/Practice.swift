import Foundation

/// A local host with three simulated players. The caller supplies the clock, just
/// like a live room. No location permission, timers or network session required.
struct Practice {
    private(set) var room: Room
    private(set) var radar = Radar()
    private(set) var fix: Fix?
    private var announcedRound = 0
    private var position: Point?
    private var pursuer: Fix?

    var isSteering: Bool { position != nil }

    /// The hands-off demo still lets a seeker rehearse the confirmation at any range.
    var catchRadius: Int? { isSteering && room.player("me")?.team == .seeker ? 20 : nil }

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
        if case .catchPlayer(let id) = action, let radius = catchRadius {
            tick(now: now)
            // Check the displayed range so a small step by the bot between pings won't spoil a catch.
            if room.active, let target = room.hidden.first(where: { $0.id == id }),
                (radar.ranges[id] ?? .max) > radius
            {
                return "Move closer to \(target.name). Confirm the catch when the clue reads \(radius) m or less."
            }
        }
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

    /// A step is relative to the last position on screen, in meters.
    mutating func move(north: Double, east: Double, now: Date) {
        guard let origin = fix?.point, let zone = room.zone, north.isFinite, east.isFinite else { return }
        let distance = min(hypot(north, east), 2 * zone.radius + 1)
        guard distance > 0 else { return }
        move(to: origin.offset(distance, bearing: atan2(east, north)), now: now)
    }

    mutating func move(to point: Point, now: Date) {
        guard point.isValid, room.active, let zone = room.zone, let me = room.player("me"),
            me.foundAt == nil, me.team == .hider || room.phase(at: now) == .seek
        else { return }

        // Resolve elapsed time at the old spot before changing direction or taking over the demo.
        tick(now: now)
        guard room.active else { return }
        position = zone.pinned(point)

        // Give immediate feedback without postponing the next timed clue or sounding a ping per step.
        let lastPing = radar.pingAt
        radar.pingAt = nil
        tick(now: now)
        if room.active { radar.pingAt = lastPing }
    }

    mutating func tick(now: Date) {
        defer {
            if !room.active {
                position = nil
                pursuer = nil
            }
        }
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
            if player.id == me.id, let position {
                fixes[me.id] = Fix(point: position, accuracy: 5, time: now)
                continue
            }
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

        // A human seeker always makes the call. A hider can take over mid-chase.
        if me.team == .hider, let seeker = room.seekers.first {
            if isSteering, elapsed >= 0, let pursuer {
                chase(me, with: seeker, from: pursuer, in: zone, fixes: &fixes, now: now)
            } else {
                pursue(me, with: seeker, in: zone, fixes: &fixes, elapsed: elapsed, now: now)
            }
            pursuer = fixes[seeker.id]
        }
        fix = room.active ? fixes[me.id] : nil
        radar.refresh(for: me, room: room, fixes: fixes, at: now)
    }

    /// Sweep the remaining hideouts, then track the player. Keep the seeker's actual
    /// position between turns so dodging costs it ground and extra taps never speed it up.
    private mutating func chase(
        _ me: Player, with seeker: Player, from prior: Fix, in zone: Zone, fixes: inout [String: Fix], now: Date
    ) {
        let since = max(prior.time, room.searchAt ?? now)
        let speed = zone.radius / 16
        var travel = max(0, now.timeIntervalSince(since)) * speed
        var point = prior.point
        let allies = room.hidden.filter { $0.id != me.id }
        for target in allies + [me] {
            guard let spot = fixes[target.id]?.point else { continue }
            let distance = point.distance(to: spot)
            let step = min(travel, distance)
            if distance > 0 { point = zone.walk(from: point, toward: spot, fraction: step / distance) }
            guard point.distance(to: spot) <= 10 else { break }
            _ = room.apply(.catchPlayer(target.id), from: seeker.id, at: now)
            travel -= step
        }
        fixes[seeker.id] = Fix(point: point, accuracy: 5, time: now)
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

extension Point {
    /// Rotate a local north/east step onto the sphere, even for a park crossing ±180°.
    fileprivate func offset(_ meters: Double, bearing: Double) -> Point {
        let radians = Double.pi / 180
        let lat = latitude * radians
        let arc = meters / 6_371_008.8
        let north = sin(arc) * cos(bearing)
        let east = sin(arc) * sin(bearing)
        let x = cos(arc) * cos(lat) - north * sin(lat)
        let z = cos(arc) * sin(lat) + north * cos(lat)
        let lon = longitude + atan2(east, x) / radians
        return Point(
            latitude: atan2(z, hypot(x, east)) / radians,
            longitude: lon > 180 ? lon - 360 : (lon < -180 ? lon + 360 : lon))
    }

    fileprivate func bearing(to other: Point) -> Double {
        let radians = Double.pi / 180
        let start = latitude * radians
        let end = other.latitude * radians
        let angle = (other.longitude - longitude) * radians
        return atan2(sin(angle) * cos(end), cos(start) * sin(end) - sin(start) * cos(end) * cos(angle))
    }
}

extension Zone {
    fileprivate var home: Point { contains(center) ? center : points[0] }

    /// A tap outside the park lands on the boundary in that direction.
    fileprivate func pinned(_ point: Point) -> Point {
        if contains(point) { return point }
        let anchor = home
        let direction = anchor.bearing(to: point)
        var lower = 0.0
        var upper = 2 * radius + 1
        while upper - lower > 0.1 {
            let distance = (lower + upper) / 2
            if contains(anchor.offset(distance, bearing: direction)) {
                lower = distance
            } else {
                upper = distance
            }
        }
        return anchor.offset(lower, bearing: direction)
    }

    fileprivate func walk(from start: Point, toward end: Point, fraction: Double) -> Point {
        let point = start.offset(start.distance(to: end) * fraction, bearing: start.bearing(to: end))
        return contains(point) ? point : start
    }
}
