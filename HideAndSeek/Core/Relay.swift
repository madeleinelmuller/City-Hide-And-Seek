import Foundation

struct Command: Codable, Equatable, Sendable {
    let token: UUID
    let round: Int
    let action: Action
    let setupID: UUID
}

enum Packet: Codable, Sendable {
    case hello(String, String, Bool, UUID?)
    case rejected(String, String)
    case state(Room)
    case receipt(UUID, Int, Int)
    case heartbeat(UUID, Int, Int)
    case request(UUID, Command)
    case reply(UUID, UUID, String?)
    case fix(UUID, Int, Fix)
    case radar(UUID, Int, Radar)
    case handoff(Room)
}

struct Delivery: Sendable {
    let to: String
    let packet: Packet
}

extension Room {
    func valid(for id: String) -> Bool {
        guard RoomCode.parse(code) == code, rules.valid, (1...8).contains(players.count),
            player(host) != nil, player(id) != nil, Set(players.map(\.id)).count == players.count,
            players.allSatisfy({ !banned.contains($0.id) }),
            standings.count <= 8, Set(standings.map(\.id)).count == standings.count,
            standings.isEmpty == (outcome == nil),
            (players + standings).allSatisfy({
                !$0.id.isEmpty && $0.id.utf8.count <= 80
                    && !$0.name.isEmpty && $0.name.utf8.count <= 96 && $0.name == Player.clean($0.name)
            }),
            (0...1_000_000_000).contains(revision), (0...1_000_000).contains(epoch),
            (1...1_000_000).contains(round), zone?.validationError == nil,
            banned.count <= 64, processed.count <= 64,
            recentPosts.allSatisfy({ player($0.key) != nil && $0.value.count <= 5 }), posts.count <= 32,
            reports.count <= 12,
            Set(posts.map(\.id)).count == posts.count, Set(reports.map(\.id)).count == reports.count,
            posts.allSatisfy({ $0.text.utf8.count <= 560 && $0.name.utf8.count <= 96 }),
            reports.allSatisfy({ $0.excerpt.utf8.count <= 560 })
        else { return false }
        guard let start = searchAt else { return endsAt == nil && outcome == nil }
        guard let end = endsAt, zone != nil, abs(start.timeIntervalSince1970) < 1e11,
            (-300...7200).contains(end.timeIntervalSince(start))
        else { return false }
        return outcome != nil || (end > start && !seekers.isEmpty && !hidden.isEmpty)
    }
}

// All mutations of a local replica pass through this value. No network, wall
// clock or UI dependency, so even elections can be exercised in a unit test.
struct Relay: Sendable {
    let me: String
    let code: String
    let name: String
    private(set) var canChat: Bool
    private(set) var room: Room?
    private(set) var radar = Radar()
    private(set) var pending: [Command] = []
    private(set) var peers: Set<String> = []
    private(set) var waitingSince: Date?
    private(set) var receipts: Set<String> = []
    var notice: String?
    var rejection: String?

    private var sent: [Delivery] = []
    private var fixes: [String: Fix] = [:]
    private var screens: [String: Radar] = [:]
    private var lastAuthority = Date.distantPast
    private var lastHello = Date.distantPast
    private var lastRefresh = Date.distantPast
    private var lastRetry = Date.distantPast
    private var separated: Set<String> = []
    private var lastContact: [String: Date] = [:]

    var hosting: Bool { room?.host == me }
    var connected: Bool { hosting || (room != nil && waitingSince == nil) }

    init(me: String, name: String, canChat: Bool, code: String, hosting: Bool, restore: Room? = nil, now: Date) {
        self.me = me
        self.code = code
        self.name = name
        self.canChat = canChat
        if var saved = restore, saved.code == code, saved.valid(for: me) {
            if saved.host == me {
                for player in saved.players where player.id != me {
                    saved.disconnect(player.id)
                    separated.insert(player.id)
                }
                _ = saved.admit(me, name: name, canChat: canChat)
                saved.expire(at: now)
            } else {
                waitingSince = now
            }
            room = saved
            restrictGuest()
        } else if hosting {
            room = Room(code: code, owner: me, name: name, canChat: canChat)
        }
    }

    mutating func drain() -> [Delivery] {
        defer { sent.removeAll(keepingCapacity: true) }
        return sent
    }

    private mutating func restrictGuest() {
        guard !canChat, !hosting, var copy = room, let i = copy.players.firstIndex(where: { $0.id == me }) else {
            return
        }
        copy.players[i].canChat = false
        room = copy.projected(for: me)
    }

    mutating func permissions(_ allowed: Bool) {
        guard allowed != canChat else { return }
        canChat = allowed
        restrictGuest()
        pending.removeAll {
            if case .post = $0.action { return true }
            return false
        }
        if hosting, var updated = room {
            _ = updated.admit(me, name: name, canChat: allowed)
            room = updated
            broadcast()
        }
        greet()
    }

    private mutating func send(_ packet: Packet, to peer: String) {
        if peers.contains(peer) { sent.append(Delivery(to: peer, packet: packet)) }
    }

    private mutating func greet() {
        for peer in peers where room == nil || room?.player(peer) != nil {
            send(.hello(code, name, canChat, room?.id), to: peer)
        }
    }

    mutating func updatePeers(_ ids: Set<String>, now: Date) {
        let lost = peers.subtracting(ids)
        peers = ids.subtracting([me])
        for peer in lost {
            if room?.player(peer) != nil { separated.insert(peer) }
            receipts.remove(peer)
            lastContact[peer] = nil
            fixes[peer] = nil
            screens[peer] = nil
            if hosting { room?.disconnect(peer) }
            if peer == room?.host { waitingSince = waitingSince ?? now }
        }
        if hosting && !lost.isEmpty { broadcast() }
        greet()
    }

    private mutating func broadcast() {
        guard hosting, let room else { return }
        receipts = [me]
        for player in room.players where player.id != me {
            send(.state(room.projected(for: player.id)), to: player.id)
        }
        if !room.active { clearPositions() }
    }

    private mutating func clearPositions() {
        radar = Radar()
        screens.removeAll()
        fixes.removeAll()
        lastRefresh = .distantPast
    }

    mutating func submit(_ action: Action, now: Date) {
        guard let current = room else { return }
        if hosting {
            notice = room?.apply(action, from: current.host, at: now)
            if notice == nil, case .remove(let target) = action {
                send(.rejected(code, "The host removed you from this room."), to: target)
                fixes[target] = nil
                screens[target] = nil
            }
            if room?.revision != current.revision { broadcast() }
        } else {
            guard pending.count < 20 else {
                notice = "Reconnect before sending more."
                return
            }
            let command = Command(token: UUID(), round: current.round, action: action, setupID: current.setupID)
            pending.append(command)
            send(.request(current.id, command), to: current.host)
        }
    }

    mutating func record(_ fix: Fix, now: Date) {
        guard let room, room.active, room.player(me)?.foundAt == nil,
            let end = room.endsAt, now < end, fix.usable(at: now)
        else { return }
        if hosting { fixes[me] = fix } else { send(.fix(room.id, room.round, fix), to: room.host) }
    }

    mutating func receive(_ packet: Packet, from sender: String, now: Date) {
        guard peers.contains(sender), rejection == nil else { return }
        switch packet {
        case .hello(let otherCode, let nickname, let chat, let session):
            guard code == otherCode, session == nil || session == room?.id else { return }
            lastContact[sender] = now
            guard hosting, let old = room else { return }
            if let error = room?.admit(sender, name: nickname, canChat: chat) {
                send(.rejected(code, error), to: sender)
            } else if old.revision != room?.revision {
                broadcast()
            } else if let room {
                if session == nil || !receipts.contains(sender) {
                    send(.state(room.projected(for: sender)), to: sender)
                } else {
                    send(.heartbeat(room.id, room.epoch, room.revision), to: sender)
                }
            }
        case .heartbeat(let id, let epoch, let revision):
            guard let room, sender == room.host, room.id == id, room.epoch == epoch else { return }
            if room.revision != revision {
                send(.hello(code, name, canChat, nil), to: sender)
            } else {
                lastAuthority = now
                waitingSince = nil
            }
        case .rejected(let otherCode, let reason):
            guard code == otherCode, room == nil || room?.host == sender else { return }
            rejection = String(reason.prefix(160))
        case .state(let incoming):
            guard incoming.host == sender, incoming.code == code, incoming.valid(for: me) else { return }
            if let old = room {
                guard incoming.id == old.id else { return }
                if sender == old.host {
                    guard
                        incoming.epoch > old.epoch
                            || (incoming.epoch == old.epoch && incoming.revision >= old.revision)
                    else { return }
                } else {
                    // An ordinary client cannot replace a healthy, present host.
                    guard old.player(sender) != nil,
                        waitingSince != nil || (hosting && separated.contains(sender)),
                        incoming.epoch > old.epoch || (incoming.epoch == old.epoch && sender < old.host)
                    else { return }
                }
                if old.host != sender || old.round != incoming.round { clearPositions() }
            }
            room = incoming.projected(for: me)
            restrictGuest()
            separated.removeAll()
            lastContact[sender] = now
            lastAuthority = now
            waitingSince = nil
            if !incoming.active || incoming.player(me)?.foundAt != nil { clearPositions() }
            pending.removeAll { incoming.processed.contains($0.token) || $0.round != incoming.round }
            send(.receipt(incoming.id, incoming.epoch, incoming.revision), to: sender)
        case .receipt(let id, let epoch, let revision):
            guard hosting, let room, id == room.id, room.epoch == epoch, room.revision == revision,
                room.player(sender) != nil
            else { return }
            receipts.insert(sender)
            separated.remove(sender)
        case .request(let id, let command):
            guard hosting, let old = room, old.id == id, old.player(sender) != nil else { return }
            if old.processed.contains(command.token) {
                send(.reply(id, command.token, nil), to: sender)
                return
            }
            guard old.round == command.round else {
                send(.reply(id, command.token, "That round has ended."), to: sender)
                return
            }
            if command.action == .ready(true), command.setupID != old.setupID {
                send(
                    .reply(id, command.token, "The setup changed. Check the new settings and ready up again."),
                    to: sender)
                return
            }
            let result = room?.apply(command.action, from: sender, at: now, token: command.token)
            if result == nil {
                room?.processed = Array((old.processed + [command.token]).suffix(64))
            }
            // Publish the accepted action before its ACK. A ready command
            // must stay pending until the player sees the new lobby state.
            if old.revision != room?.revision { broadcast() }
            send(.reply(id, command.token, result), to: sender)
        case .reply(let id, let token, let message):
            guard id == room?.id, sender == room?.host, pending.contains(where: { $0.token == token }) else { return }
            pending.removeAll { $0.token == token }
            notice = message
        case .fix(let id, let round, let fix):
            guard hosting, let room, id == room.id, room.active, room.round == round,
                let player = room.player(sender), player.online, player.foundAt == nil,
                fix.usable(at: now), fix.time > (fixes[sender]?.time ?? .distantPast)
            else { return }
            fixes[sender] = fix
        case .radar(let id, let round, let screen):
            guard let room, sender == room.host, id == room.id, room.round == round, room.active,
                let viewer = room.player(me), viewer.foundAt == nil,
                let sampled = screen.sampledAt, sampled > (radar.sampledAt ?? .distantPast),
                (-5...20).contains(now.timeIntervalSince(sampled)),
                screen.allies.allSatisfy({
                    $0.key != me && room.player($0.key)?.team == viewer.team && $0.value.usable(at: sampled)
                }),
                screen.ranges.allSatisfy({
                    room.player($0.key)?.team == viewer.team.other && (0...21_000_000).contains($0.value)
                })
            else { return }
            radar = screen
        case .handoff(let next):
            guard let old = room, old.host == sender, old.id == next.id, next.code == code,
                next.epoch == old.epoch + 1, next.valid(for: me), old.player(next.host) != nil,
                next.player(sender) == nil
            else { return }
            room = next
            restrictGuest()
            clearPositions()
            waitingSince = hosting ? nil : now
            if hosting { assumeControl(now: now) }
        }
    }

    mutating func tick(now: Date) {
        guard rejection == nil else { return }
        if now.timeIntervalSince(lastHello) >= 4 {
            lastHello = now
            greet()
        }
        guard let old = room else { return }
        if !hosting {
            if now.timeIntervalSince(lastAuthority) > 12 {
                waitingSince = waitingSince ?? now
            }
            if let since = waitingSince, now.timeIntervalSince(since) >= 15 {
                let candidates = old.players.map(\.id).filter {
                    $0 == me || ($0 != old.host && now.timeIntervalSince(lastContact[$0] ?? .distantPast) <= 12)
                }
                if candidates.min() == me {
                    var elected = old
                    elected.host = me
                    elected.epoch += 1
                    room = elected
                    assumeControl(now: now)
                }
            }
            if !hosting && now.timeIntervalSince(lastRetry) >= 3 {
                lastRetry = now
                for command in pending { send(.request(old.id, command), to: old.host) }
            }
            return
        }
        for player in old.players where player.id != me && player.online {
            if now.timeIntervalSince(lastContact[player.id] ?? .distantPast) > 15 {
                separated.insert(player.id)
                room?.disconnect(player.id)
            }
        }
        room?.expire(at: now)
        if room?.revision != old.revision { broadcast() }
        guard let room, room.active, now.timeIntervalSince(lastRefresh) >= 2 else { return }
        lastRefresh = now
        fixes = fixes.filter { $0.value.usable(at: now) && room.player($0.key)?.foundAt == nil }
        for player in room.players where player.online {
            var screen = screens[player.id] ?? Radar()
            screen.refresh(for: player, room: room, fixes: fixes, at: now)
            screens[player.id] = screen
            if player.id == me { radar = screen } else { send(.radar(room.id, room.round, screen), to: player.id) }
        }
    }

    private mutating func assumeControl(now: Date) {
        waitingSince = nil
        clearPositions()
        guard var current = room else { return }
        _ = current.admit(me, name: name, canChat: canChat)
        for player in current.players where player.id != me && !peers.contains(player.id) {
            current.disconnect(player.id)
        }
        current.revision += 1
        current.expire(at: now)
        room = current
        let queue = pending
        pending.removeAll()
        for command in queue where command.round == current.round && !current.processed.contains(command.token) {
            if command.action == .ready(true) && command.setupID != current.setupID { continue }
            submit(command.action, now: now)
        }
        broadcast()
    }

    mutating func leave(now: Date) {
        guard var next = room else { return }
        if hosting {
            guard let successor = next.players.filter(\.online).map(\.id).filter(peers.contains).min() else { return }
            next.host = successor
            next.epoch += 1
            _ = next.apply(.leave, from: me, at: now)
            for player in next.players {
                // Only the new authority receives the report queue.
                send(.handoff(player.id == successor ? next : next.projected(for: player.id)), to: player.id)
            }
        } else {
            submit(.leave, now: now)
        }
    }
}
