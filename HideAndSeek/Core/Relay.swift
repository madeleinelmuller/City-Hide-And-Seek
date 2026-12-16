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
    case withdraw(UUID, Int, String)
    case radar(UUID, Int, Radar)
    case handoff(Room)
}

struct Delivery: Sendable {
    let to: String
    let packet: Packet
}

extension Room {
    func valid(for id: String) -> Bool {
        func identifier(_ value: String) -> Bool { !value.isEmpty && value.utf8.count <= 80 }
        func nickname(_ value: String) -> Bool {
            !value.isEmpty && value.utf8.count <= 96 && value == Player.clean(value)
        }
        guard RoomCode.parse(code) == code, rules.valid, (1...8).contains(players.count),
            player(host)?.online == true, player(id) != nil, Set(players.map(\.id)).count == players.count,
            players.allSatisfy({ !banned.contains($0.id) }), validSeries,
            (players + standings).allSatisfy({ identifier($0.id) && nickname($0.name) }),
            Set(players.map { $0.name.lowercased() }).count == players.count,
            (0...1_000_000_000).contains(revision), (0...1_000_000).contains(epoch), epoch <= revision,
            zone?.validationError == nil, banned.count <= 64, banned.allSatisfy(identifier),
            processed.count <= 64, Set(processed).count == processed.count,
            recentPosts.allSatisfy({ player($0.key) != nil && $0.value.count <= 5 }), posts.count <= 32,
            reports.count <= 12,
            Set(posts.map(\.id)).count == posts.count, Set(reports.map(\.id)).count == reports.count,
            posts.allSatisfy({
                identifier($0.sender) && nickname($0.name) && !$0.text.isEmpty && $0.text.utf8.count <= 560
                    && Player.clean($0.text, limit: 280) == $0.text && abs($0.sentAt.timeIntervalSince1970) < 1e11
            }),
            reports.allSatisfy({
                identifier($0.reporter) && identifier($0.subject) && $0.reporter != $0.subject
                    && nickname($0.name) && $0.excerpt.utf8.count <= 560
            })
        else { return false }
        guard let start = searchAt else { return endsAt == nil && outcome == nil }
        guard let end = endsAt, zone != nil, abs(start.timeIntervalSince1970) < 1e11,
            (-Double(rules.headStart)...7200).contains(end.timeIntervalSince(start))
        else { return false }
        return outcome != nil
            || (end > start && !seekers.isEmpty && !hidden.isEmpty && players.allSatisfy(\.ready))
    }

    // Resolve competing authorities identically on both phones. An isolated
    // guest can increment its epoch without ever seeing a finish or rematch.
    fileprivate func winsElection(over other: Room) -> Bool {
        guard epoch > 0 || other.epoch > 0 else { return false }
        if round != other.round { return round > other.round }
        if (outcome == nil) != (other.outcome == nil) { return outcome != nil }
        if active != other.active { return active }
        if setupID == other.setupID, searchAt == other.searchAt {
            // A separated phone will time out by itself, even if the other
            // players already finished. Prefer that confirmed result. Two
            // timeouts can also differ if a player missed a time extension.
            if let outcome, let previous = other.outcome {
                if (outcome == .escaped) != (previous == .escaped) { return outcome != .escaped }
                if let end = endsAt, let otherEnd = other.endsAt, end != otherEnd {
                    return outcome == .escaped ? end > otherEnd : end < otherEnd
                }
            }
        }
        if active {
            let confirmed = roundRoster.filter { $0.foundAt != nil }.count
            let prior = other.roundRoster.filter { $0.foundAt != nil }.count
            if confirmed != prior { return confirmed > prior }
        }
        if epoch != other.epoch { return epoch > other.epoch }
        return host < other.host
    }

    // A retry is identical. A later snapshot from this authority can skip
    // revisions, but it cannot undo a start, a catch or a published result.
    fileprivate func follows(_ previous: Room, for viewer: String) -> Bool {
        guard round >= previous.round, revision >= previous.revision else { return false }
        if revision == previous.revision {
            if self == previous { return true }
            // A local chat restriction can redact this revision without the
            // host ever seeing the permission change. Compare the same view.
            guard previous.player(viewer)?.canChat == false,
                let index = players.firstIndex(where: { $0.id == viewer }), players[index].canChat
            else { return false }
            var restricted = self
            restricted.players[index].canChat = false
            return restricted.projected(for: viewer) == previous
        }
        if setupID == previous.setupID {
            guard round == previous.round, zone == previous.zone,
                player(viewer)?.team == previous.player(viewer)?.team,
                rules.headStart == previous.rules.headStart, rules.minutes == previous.rules.minutes,
                searchAt != nil || rules.ping == previous.rules.ping
            else { return false }
        }
        guard round == previous.round, previous.searchAt != nil else { return true }
        guard searchAt == previous.searchAt, setupID == previous.setupID,
            players.allSatisfy({ previous.player($0.id) != nil })
        else { return false }
        if previous.outcome != nil {
            return outcome == previous.outcome && endsAt == previous.endsAt && standings == previous.standings
                && earlyExits == previous.earlyExits
        }
        let before = previous.roundRoster
        if previous.earlyExits != nil && (earlyExits == nil || before.count != roundRoster.count) { return false }
        return roundRoster.allSatisfy { player in
            guard let old = before.first(where: { $0.id == player.id }), player.team == old.team,
                player.name == old.name, player.previousScore == old.previousScore
            else { return false }
            return old.foundAt == nil || (player.foundAt == old.foundAt && player.foundBy == old.foundBy)
        }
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
    // Keep only the timestamp after withdrawal so a duplicate cannot restore the pin.
    private var fixTimes: [String: Date] = [:]
    private var screens: [String: Radar] = [:]
    private var paused: Set<String> = []
    private var lastAuthority = Date.distantPast
    private var lastHello = Date.distantPast
    private var lastRefresh = Date.distantPast
    private var lastRetry = Date.distantPast
    private var separated: Set<String> = []
    private var lastContact: [String: Date] = [:]
    private var competingSince: [String: Date] = [:]

    var hosting: Bool { room?.host == me }
    var connected: Bool { rejection == nil && (hosting || (room != nil && waitingSince == nil)) }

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
            room = saved.host == me ? saved : guestView(of: saved)
        } else if hosting {
            room = Room(code: code, owner: me, name: name, canChat: canChat)
        }
        if self.hosting { receipts = [me] }
        // A saved lobby is not proof of current consent or an in-zone fix.
        // A guest queues the withdrawal until reconnection or election.
        if let room, room.searchAt == nil, room.player(me)?.ready == true {
            submit(.ready(false), now: now)
        }
    }

    mutating func drain() -> [Delivery] {
        defer { sent.removeAll(keepingCapacity: true) }
        return sent
    }

    private func guestView(of snapshot: Room) -> Room {
        var copy = snapshot
        if !canChat, let index = copy.players.firstIndex(where: { $0.id == me }) {
            copy.players[index].canChat = false
        }
        return copy.projected(for: me)
    }

    mutating func permissions(_ allowed: Bool) {
        guard allowed != canChat else { return }
        canChat = allowed
        if let room, !hosting { self.room = guestView(of: room) }
        sent.removeAll { delivery in
            if case .request(_, let command) = delivery.packet, case .post = command.action { return true }
            return false
        }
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
        let revision = room?.revision
        peers = ids.subtracting([me])
        sent.removeAll { lost.contains($0.to) }
        for peer in lost {
            if room?.player(peer) != nil { separated.insert(peer) }
            receipts.remove(peer)
            lastContact[peer] = nil
            competingSince[peer] = nil
            if hosting {
                forgetPosition(of: peer)
                room?.disconnect(peer)
            }
            if peer == room?.host {
                waitingSince = waitingSince ?? now
                clearPositions()
            }
        }
        if room?.revision != revision { broadcast() }
        greet()
    }

    private mutating func broadcast() {
        guard hosting, let room else { return }
        receipts = [me]
        for player in room.players where player.id != me {
            send(.state(room.projected(for: player.id)), to: player.id)
        }
        prunePositions(in: room)
    }

    private mutating func clearPositions() {
        sent.removeAll {
            switch $0.packet {
            case .fix, .radar: true
            default: false
            }
        }
        radar = Radar()
        screens.removeAll()
        fixes.removeAll()
        fixTimes.removeAll()
        lastRefresh = .distantPast
    }

    private mutating func forgetPosition(of id: String) {
        fixes[id] = nil
        screens[id] = nil
        for viewer in screens.keys {
            screens[viewer]?.allies[id] = nil
            screens[viewer]?.ranges[id] = nil
        }
        radar.allies[id] = nil
        radar.ranges[id] = nil
        let isMine = id == me
        if isMine { radar = Radar() }
        sent.removeAll {
            switch $0.packet {
            case .fix: isMine
            case .radar(_, _, let screen): $0.to == id || screen.allies[id] != nil || screen.ranges[id] != nil
            default: false
            }
        }
    }

    private mutating func prunePositions(in room: Room) {
        guard room.active else {
            paused.removeAll()
            clearPositions()
            return
        }
        let playing = Set(room.players.filter { $0.online && $0.foundAt == nil }.map(\.id))
        let known = Set(fixes.keys).union(screens.keys).union(radar.allies.keys).union(radar.ranges.keys)
        for id in known.union([me]).subtracting(playing) { forgetPosition(of: id) }
        paused.formIntersection(room.players.map(\.id))
    }

    // Remove the cached fix and any derived clues immediately. A new, usable
    // fix is the only event that resumes sharing for this seat.
    mutating func withdrawFix() {
        guard let room, room.active else { return }
        withdraw(me, in: room)
    }

    private mutating func withdraw(_ id: String, in room: Room) {
        forgetPosition(of: id)
        if hosting && paused.contains(id) { return }
        paused.insert(id)
        let packet = Packet.withdraw(room.id, room.round, id)
        if hosting {
            for player in room.players where player.id != me && player.id != id && player.online {
                send(packet, to: player.id)
            }
        } else {
            send(packet, to: room.host)
        }
    }

    mutating func submit(_ action: Action, now: Date) {
        guard let current = room, rejection == nil else { return }
        if case .post = action, !canChat {
            notice = "Chat is unavailable for this account."
            return
        }
        if hosting {
            notice = room?.apply(action, from: current.host, at: now)
            if notice == nil, case .remove(let target) = action {
                send(.rejected(code, "The host removed you from this room."), to: target)
                forgetPosition(of: target)
            }
            if room?.revision != current.revision { broadcast() }
        } else {
            // Queued commands may outlive an election. Never let an action
            // submitted as a guest acquire host privileges on replay.
            switch action {
            case .ready, .catchPlayer, .post, .report: break
            case .leave:
                leave(now: now)
                return
            default:
                notice = "Only the host can do that."
                return
            }
            // Retrying an earlier check-in must not undo a later withdrawal.
            if case .ready(let ready) = action {
                pending.removeAll { $0.action == .ready(!ready) }
                sent.removeAll {
                    if case .request(_, let command) = $0.packet { return command.action == .ready(!ready) }
                    return false
                }
            }
            // Leave a slot for withdrawing consent even if chat fills up offline.
            let reserve = current.searchAt == nil && current.player(me)?.ready == true && action != .ready(false)
            guard pending.count < (reserve ? 19 : 20) else {
                notice = "Reconnect before sending more."
                return
            }
            let command = Command(token: UUID(), round: current.round, action: action, setupID: current.setupID)
            pending.append(command)
            if connected { send(.request(current.id, command), to: current.host) }
        }
    }

    mutating func record(_ fix: Fix, now: Date) {
        guard let room, room.active, connected, hosting || now.timeIntervalSince(lastAuthority) <= 12,
            let player = room.player(me), player.online, player.foundAt == nil,
            let end = room.endsAt, now < end, fix.usable(at: now), fix.time > (fixTimes[me] ?? .distantPast)
        else { return }
        fixTimes[me] = fix.time
        paused.remove(me)
        if hosting { fixes[me] = fix } else { send(.fix(room.id, room.round, fix), to: room.host) }
    }

    mutating func receive(_ packet: Packet, from sender: String, now: Date) {
        guard peers.contains(sender), rejection == nil else { return }
        switch packet {
        case .hello(let otherCode, let nickname, let chat, let session):
            guard code == otherCode, session == nil || session == room?.id else { return }
            lastContact[sender] = now
            guard hosting, let old = room else { return }
            // A reconnect identifies an existing seat. A delayed greeting
            // after a voluntary departure must not create a new seat.
            if session != nil, old.player(sender) == nil {
                send(.rejected(code, "You’re no longer in this room."), to: sender)
                return
            }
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
            guard let room, sender == room.host, room.id == id, epoch >= room.epoch, revision >= room.revision
            else { return }
            if room.epoch != epoch || room.revision != revision {
                // The host may already have our receipt from before a crash.
                // Advertise the version actually restored and wait for it to catch up.
                waitingSince = waitingSince ?? now
                clearPositions()
                send(.receipt(room.id, room.epoch, room.revision), to: sender)
            } else {
                lastAuthority = now
                waitingSince = nil
                // The locally redacted revision is incomplete. Ask for it again
                // without interrupting an otherwise healthy game.
                if canChat && room.player(me)?.canChat == false {
                    send(.receipt(room.id, room.epoch, room.revision - 1), to: sender)
                }
                if paused.contains(me) { send(.withdraw(room.id, room.round, me), to: sender) }
            }
        case .rejected(let otherCode, let reason):
            guard code == otherCode, room == nil || room?.host == sender else { return }
            rejection = String(reason.prefix(160))
            sent.removeAll()
            pending.removeAll()
            clearPositions()
        case .state(let incoming):
            guard incoming.host == sender, incoming.code == code, incoming.valid(for: me) else { return }
            let view = guestView(of: incoming)
            if let old = room {
                guard incoming.id == old.id else { return }
                if sender == old.host {
                    guard incoming.epoch >= old.epoch, view.follows(old, for: me) else { return }
                } else {
                    guard old.player(sender) != nil, waitingSince != nil || hosting,
                        incoming.winsElection(over: old)
                    else { return }
                    if hosting && !separated.contains(sender) {
                        // During one-way loss we still receive greetings while the
                        // other phone elects itself. Require a fresh receipt before
                        // treating those greetings as proof of a two-way link.
                        guard let since = competingSince[sender] else {
                            competingSince[sender] = now
                            receipts.remove(sender)
                            send(.state(old.projected(for: sender)), to: sender)
                            return
                        }
                        guard now.timeIntervalSince(since) >= 15 else { return }
                    }
                }
                if old.host != sender || old.round != incoming.round || old.epoch != incoming.epoch {
                    clearPositions()
                    paused = old.round == incoming.round ? paused.intersection([me]) : []
                }
            }
            room = view
            separated.removeAll()
            competingSince.removeAll()
            lastContact[sender] = now
            lastAuthority = now
            waitingSince = nil
            prunePositions(in: incoming)
            pending.removeAll { incoming.processed.contains($0.token) || $0.round != incoming.round }
            send(.receipt(incoming.id, incoming.epoch, incoming.revision), to: sender)
            if paused.contains(me) { send(.withdraw(incoming.id, incoming.round, me), to: sender) }
        case .receipt(let id, let epoch, let revision):
            guard hosting, let room, id == room.id, room.epoch >= epoch, room.revision >= revision,
                room.player(sender)?.online == true
            else { return }
            guard revision == room.revision, epoch == room.epoch else {
                if receipts.contains(sender) { send(.state(room.projected(for: sender)), to: sender) }
                return
            }
            receipts.insert(sender)
            separated.remove(sender)
            competingSince[sender] = nil
        case .request(let id, let command):
            guard hosting, let old = room, old.id == id, let actor = old.player(sender) else { return }
            if old.processed.contains(command.token) {
                send(.state(old.projected(for: sender)), to: sender)
                send(.reply(id, command.token, nil), to: sender)
                return
            }
            guard old.round == command.round else {
                send(.reply(id, command.token, "That round has ended."), to: sender)
                return
            }
            if case .ready = command.action, command.setupID != old.setupID {
                send(
                    .reply(id, command.token, "The setup changed. Check the new settings and ready up again."),
                    to: sender)
                return
            }
            // The reliable departure can arrive just after the heartbeat timeout.
            if command.action == .leave, !actor.online {
                _ = room?.admit(sender, name: actor.name, canChat: actor.canChat)
            }
            let result = room?.apply(command.action, from: sender, at: now, token: command.token)
            if result == nil {
                room?.processed = Array((old.processed + [command.token]).suffix(64))
                if command.action == .leave { forgetPosition(of: sender) }
            }
            // Publish the accepted action before its ACK. A ready command
            // must stay pending until the player sees the new lobby state.
            if old.revision != room?.revision { broadcast() }
            send(.reply(id, command.token, result), to: sender)
        case .reply(let id, let token, let message):
            // A successful reply can survive a lost state packet. Keep the
            // command pending until its token arrives in a snapshot.
            guard id == room?.id, sender == room?.host, let message,
                pending.contains(where: { $0.token == token })
            else { return }
            pending.removeAll { $0.token == token }
            notice = message
        case .fix(let id, let round, let fix):
            guard hosting, let room, id == room.id, room.active, room.round == round,
                let end = room.endsAt, now < end, let player = room.player(sender), player.online,
                player.foundAt == nil,
                fix.usable(at: now), fix.time > (fixTimes[sender] ?? .distantPast)
            else { return }
            fixTimes[sender] = fix.time
            paused.remove(sender)
            fixes[sender] = fix
        case .withdraw(let id, let round, let target):
            guard let room, id == room.id, room.round == round, room.active, room.player(target) != nil else {
                return
            }
            if hosting, sender == target {
                withdraw(target, in: room)
            } else if sender == room.host, target != me {
                forgetPosition(of: target)
            }
        case .radar(let id, let round, let screen):
            guard let room, sender == room.host, id == room.id, room.round == round, room.active,
                connected, !paused.contains(me), let end = room.endsAt, now < end,
                let viewer = room.player(me), viewer.foundAt == nil, viewer.online,
                let sampled = screen.sampledAt, sampled > (radar.sampledAt ?? .distantPast),
                (-5...20).contains(now.timeIntervalSince(sampled)),
                screen.allies.allSatisfy({
                    guard let ally = room.player($0.key) else { return false }
                    return ally.id != me && ally.online && ally.foundAt == nil && ally.team == viewer.team
                        && $0.value.usable(at: sampled)
                }),
                screen.ranges.allSatisfy({
                    guard let opponent = room.player($0.key) else { return false }
                    return opponent.online && opponent.foundAt == nil && opponent.team == viewer.team.other
                        && (10...21_000_000).contains($0.value) && $0.value.isMultiple(of: 10)
                })
            else { return }
            if let ping = screen.pingAt {
                guard let start = room.searchAt, ping >= start, ping <= sampled else { return }
            } else if !screen.ranges.isEmpty {
                return
            }
            radar = screen
            radar.allies = radar.allies.filter { $0.value.usable(at: now) }
        case .handoff(let next):
            // The old host may have admitted the successor in a missed lobby
            // update. follows() still rejects new seats during a running round.
            guard let old = room, old.host == sender, old.id == next.id, next.code == code,
                next.epoch == old.epoch + 1, next.valid(for: me), !old.banned.contains(next.host),
                next.player(sender) == nil, next.follows(old, for: me)
            else { return }
            room = next.host == me ? next : guestView(of: next)
            pending.removeAll { next.processed.contains($0.token) || $0.round != next.round }
            clearPositions()
            paused = old.round == next.round && next.active ? paused.intersection([me]) : []
            waitingSince = hosting ? nil : now
            if hosting { assumeControl(now: now) }
        }
    }

    mutating func tick(now: Date) {
        guard rejection == nil else { return }
        if now.timeIntervalSince(lastHello) >= 4 {
            lastHello = now
            greet()
            if hosting, let room, room.outcome != nil {
                for player in room.players where player.online && !receipts.contains(player.id) {
                    send(.state(room.projected(for: player.id)), to: player.id)
                }
            }
        }
        guard let old = room else { return }
        if !hosting {
            if now.timeIntervalSince(lastAuthority) > 12 {
                waitingSince = waitingSince ?? now
                clearPositions()
            } else if let end = old.endsAt, now >= end {
                clearPositions()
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
            if !hosting && connected && now.timeIntervalSince(lastRetry) >= 3 {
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
        for player in room.players where player.online && player.foundAt == nil && !paused.contains(player.id) {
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
            // Restored guests can be elected before either has seen the other online.
            separated.insert(player.id)
            current.disconnect(player.id)
        }
        current.revision += 1
        current.expire(at: now)
        room = current
        let queue = pending
        pending.removeAll()
        for command in queue where command.round == current.round && !current.processed.contains(command.token) {
            if case .ready = command.action, command.setupID != current.setupID { continue }
            submit(command.action, now: now)
        }
        broadcast()
    }

    mutating func leave(now: Date) {
        guard var next = room else { return }
        defer {
            clearPositions()
            pending.removeAll()
            room = nil
            peers.removeAll()
        }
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
            // Leaving must work even when all twenty retry slots are full.
            sent.removeAll()
            let command = Command(token: UUID(), round: next.round, action: .leave, setupID: next.setupID)
            send(.request(next.id, command), to: next.host)
        }
    }
}
