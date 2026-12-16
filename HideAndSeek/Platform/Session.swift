import Foundation
import Observation

@MainActor @Observable
final class Session {
    let gps = Positioning()
    private(set) var room: Room?
    private(set) var me = ""
    private(set) var now: Date
    private(set) var connecting = false
    private(set) var connection = ""
    private(set) var offline = false
    private(set) var practicing = false
    private(set) var blocked: Set<String> = []
    private(set) var saved = Archive.load()
    private(set) var radar = Radar()
    private(set) var pending = 0
    private(set) var awaitingResult = 0
    private(set) var checkingIn = false
    private(set) var sharing = false
    private(set) var background = false
    private(set) var simulatedFix: Fix?
    private(set) var steering = false
    private(set) var catchRadius: Int?
    private(set) var clues = ClueHistory()
    var haptics = UserDefaults.standard.object(forKey: "com.hideandseek.haptics") as? Bool ?? true {
        didSet { UserDefaults.standard.set(haptics, forKey: "com.hideandseek.haptics") }
    }
    var keepAwake = UserDefaults.standard.bool(forKey: "com.hideandseek.keepAwake") {
        didSet { UserDefaults.standard.set(keepAwake, forKey: "com.hideandseek.keepAwake") }
    }
    var error: String?
    var sounds = UserDefaults.standard.object(forKey: "com.hideandseek.soundsEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sounds, forKey: "com.hideandseek.soundsEnabled") }
    }
    var name = UserDefaults.standard.string(forKey: "com.hideandseek.displayName") ?? "" {
        didSet { UserDefaults.standard.set(name, forKey: "com.hideandseek.displayName") }
    }

    @ObservationIgnored private var relay: Relay?
    @ObservationIgnored private var practice: Practice?
    private let clock: () -> Date
    private let link = GameLink()
    private let chime = Chime()
    @ObservationIgnored private var tracking = false
    @ObservationIgnored private var lastFix = Date.distantPast
    @ObservationIgnored private var lastPhase: Phase?
    @ObservationIgnored private var stoppedSaving = false

    var player: Player? { room?.player(me) }
    var isHost: Bool { room?.host == me }
    var phase: Phase? { room?.phase(at: now) }
    var point: Point? { practicing ? simulatedFix?.point : gps.point }
    var outside: Bool {
        guard let point, let zone = room?.zone else { return false }
        return !zone.contains(point)
    }

    init(clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        now = clock()
        link.onStatus = { [weak self] message in self?.connection = message }
        link.onFailure = { [weak self] message in
            self?.reset(keepSave: true)
            self?.error = message
        }
        link.onData = { [weak self] data, peer in
            guard let self, let packet = Wire.decode(data) else { return }
            self.relay?.receive(packet, from: peer, now: self.clock())
            self.publish()
        }
        link.onPeers = { [weak self] peers in
            guard let self, self.relay != nil else { return }
            self.relay?.updatePeers(peers, now: self.clock())
            self.publish()
        }
        gps.onFix = { [weak self] point, accuracy, date in
            self?.didLocate(Fix(point: point, accuracy: accuracy, time: date))
        }
    }

    func start(code: String? = nil, restoring: Bool = false, plannedZone: Zone? = nil) {
        let save = restoring ? saved : nil
        guard !restoring || save?.usable(at: clock()) == true else {
            discard()
            error = "The saved room has expired."
            return
        }
        let hosting = save.map { $0.room.host == $0.me } ?? (code == nil)
        let target = save?.room.code ?? code ?? RoomCode.make()
        let nickname = save.flatMap { $0.room.player($0.me)?.name } ?? name
        now = clock()
        connection = "Connecting to Game Center…"
        connecting = true
        link.onIdentity = { [weak self] id, chat in
            guard let self else { return }
            if self.relay == nil {
                self.now = self.clock()
                if let save, !save.usable(at: self.now) {
                    self.reset(keepSave: false)
                    self.error = "The saved room has expired."
                    return
                }
                if let save, save.me != id {
                    self.reset(keepSave: true)
                    self.error = "Rejoin with the original Game Center account on this iPhone."
                    return
                }
                self.me = id
                self.blocked = save?.blocked ?? []
                self.relay = Relay(
                    me: id, name: nickname, canChat: chat, code: target,
                    hosting: hosting, restore: save?.room, now: self.now)
                if hosting, save == nil, let plannedZone, plannedZone.validationError == nil {
                    self.relay?.submit(.zone(plannedZone), now: self.now)
                }
            } else {
                self.relay?.permissions(chat)
            }
            self.publish()
        }
        link.connect(code: target, hosting: hosting)
    }

    func rehearse() {
        now = clock()
        practicing = true
        me = "me"
        practice = Practice(name: name.isEmpty ? "You" : name, now: now)
        publish()
    }

    func move(to point: Point) {
        guard practicing, room?.active == true else { return }
        now = clock()
        practice?.move(to: point, now: now)
        publish()
    }

    func step(north: Double, east: Double) {
        guard practicing, room?.active == true else { return }
        now = clock()
        practice?.move(north: north, east: east, now: now)
        publish()
    }

    func perform(_ action: Action) {
        now = clock()
        if practicing { error = practice?.submit(action, now: now) } else { relay?.submit(action, now: now) }
        publish()
    }

    func tick() {
        guard relay != nil || practice != nil else { return }
        now = clock()
        if practicing { practice?.tick(now: now) } else { relay?.tick(now: now) }
        publish()
    }

    func resume() {
        link.resume()
        tick()
        if saved?.usable(at: clock()) == false && room == nil { discard() }
    }

    func block(_ id: String, report post: UUID? = nil, notifyHost: Bool = false) {
        if blocked.remove(id) == nil {
            blocked.insert(id)
            if notifyHost { perform(.report(id, post)) }
        }
        publish()
    }

    var withdrawingReadiness: Bool {
        pending > 0 && relay?.pending.contains(where: { $0.action == .ready(false) }) == true
    }

    func checkIn() {
        guard phase == .lobby, room?.zone != nil, !withdrawingReadiness else { return }
        // GPS can be running before the host has acknowledged our check-in.
        // Stop locally even if the network cannot yet deliver the withdrawal.
        let submitted = sharing || player?.ready == true
        if submitted || checkingIn {
            checkingIn = false
            sharing = false
            if submitted { perform(.ready(false)) }
            syncGPS()
        } else if practicing {
            perform(.ready(true))
        } else {
            checkingIn = true
            syncGPS()
            if let point = gps.point, let accuracy = gps.accuracy, let time = gps.updatedAt {
                didLocate(Fix(point: point, accuracy: accuracy, time: time))
            }
        }
    }

    func pauseSharing() {
        guard !practicing, sharing, room?.active == true else { return }
        sharing = false
        background = false
        syncGPS()
        relay?.withdrawFix()
        publish()
    }

    func resumeSharing() {
        guard !practicing, room?.active == true, player?.foundAt == nil,
            let end = room?.endsAt, end > clock()
        else { return }
        lastFix = .distantPast
        sharing = true
        syncGPS()
    }

    func setBackground(_ enabled: Bool) {
        guard !practicing, sharing, room?.active == true else { return }
        guard let end = room?.endsAt, end > clock() else {
            tick()
            return
        }
        background = enabled
        if enabled { gps.requestAlways() }
        if tracking { gps.start(background: enabled && room?.active == true) }
    }

    func editorClosed() {
        if !tracking { gps.stop() }
    }

    private func didLocate(_ fix: Fix) {
        let date = clock()
        if room?.active == true, let end = room?.endsAt, date >= end {
            tick()
            return
        }
        if checkingIn, phase == .lobby, fix.usable(at: date), room?.zone?.contains(fix.point) == true {
            checkingIn = false
            sharing = true
            perform(.ready(true))
        }
        guard sharing, room?.active == true, date.timeIntervalSince(lastFix) >= 1.5 else { return }
        lastFix = date
        relay?.record(fix, now: date)
        flush()
    }

    private func syncGPS() {
        let inTime = room?.endsAt.map { $0 > now } ?? false
        let playing = room?.active == true && player?.foundAt == nil && inTime
        let needed = !practicing && (checkingIn || (sharing && (playing || phase == .lobby)))
        if needed && (!tracking || phase != lastPhase) { gps.start(background: background && playing) }
        if !needed && tracking { gps.stop() }
        tracking = needed
    }

    private func flush() {
        for delivery in relay?.drain() ?? [] {
            do { link.send(try Wire.encode(delivery.packet), to: delivery.to) } catch {
                self.error = "An update was too large to send."
            }
        }
    }

    private func publish() {
        if let reason = relay?.rejection {
            reset(keepSave: false)
            error = reason
            return
        }
        flush()
        if let message = relay?.notice {
            error = message
            relay?.notice = nil
        }
        guard let state = practice?.room ?? relay?.room else { return }
        let before = room
        let view = state.projected(for: me)
        if view != room { room = view }
        if connecting { connecting = false }
        if !practicing {
            link.setHosting(state.host == me)
            offline = relay?.connected == false
            pending = relay?.pending.count ?? 0
            awaitingResult =
                isHost && state.outcome != nil
                ? state.players.filter { relay?.receipts.contains($0.id) != true }.count : 0
            if !stoppedSaving
                && (saved?.room != state || saved?.blocked != blocked
                    || now.timeIntervalSince(saved?.savedAt ?? .distantPast) > 300)
            {
                let save = SavePoint(me: me, room: state, blocked: blocked, savedAt: clock())
                do {
                    try Archive.write(save)
                    saved = save
                } catch {
                    stoppedSaving = true
                    self.error = "This game is live, but this iPhone couldn’t save it for recovery."
                }
            }
        } else {
            simulatedFix = practice?.fix
            steering = practice?.isSteering ?? false
            catchRadius = practice?.catchRadius
        }
        let changedSetup = before?.round != state.round || before?.setupID != state.setupID
        if phase != .lobby || changedSetup { checkingIn = false }
        // A guest can reach the local deadline before receiving a result or
        // an extension. A late packet must never restart background tracking.
        let deadline = min(before?.endsAt ?? .distantFuture, state.endsAt ?? .distantFuture)
        let expired = state.active && deadline <= clock()
        // A restored seat may still have a live pin on the host. Withdraw it
        // upon reconnection until the player opts in and supplies a fresh fix.
        if state.active && (changedSetup || (sharing && expired)) {
            relay?.withdrawFix()
            flush()
        }
        if changedSetup || expired || phase == .finished || player?.foundAt != nil
            || (phase == .lobby && player?.ready == false && pending == 0)
        {
            sharing = false
            background = false
        }
        let live = practicing || sharing
        let fresh = live ? (practice?.radar ?? relay?.radar ?? Radar()) : Radar()
        if before?.host != state.host || before?.round != state.round || phase != .seek || offline || !live {
            clues = ClueHistory()
        } else {
            var next = clues
            next.observe(fresh, interval: state.rules.ping, now: now)
            if clues != next { clues = next }
        }
        if sounds && lastPhase != nil {
            if lastPhase != phase {
                chime.play(phase == .finished ? .finish : .start)
            } else if radar.pingAt != fresh.pingAt && !fresh.ranges.isEmpty {
                chime.play(.ping)
            } else if let latest = view.posts.last, latest.id != before?.posts.last?.id,
                latest.sender != me, !blocked.contains(latest.sender)
            {
                chime.play(.message)
            }
        }
        if radar != fresh { radar = fresh }
        syncGPS()
        lastPhase = phase
    }

    func discard() {
        Archive.clear()
        saved = nil
    }

    func leave() {
        relay?.leave(now: clock())
        flush()
        reset(keepSave: practicing || room == nil, flushing: room != nil)
    }

    private func reset(keepSave: Bool, flushing: Bool = false) {
        relay = nil
        practice = nil
        link.onIdentity = nil
        link.stop(flushing: flushing)
        gps.stop()
        tracking = false
        lastPhase = nil
        lastFix = .distantPast
        me = ""
        offline = false
        sharing = false
        background = false
        room = nil
        pending = 0
        awaitingResult = 0
        blocked.removeAll()
        practicing = false
        connecting = false
        checkingIn = false
        simulatedFix = nil
        steering = false
        catchRadius = nil
        clues = ClueHistory()
        radar = Radar()
        stoppedSaving = false
        if !keepSave { discard() }
    }
}
