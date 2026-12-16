import Foundation

@MainActor final class Positioning {
    var denied = false
    var point: Point?
    var accuracy: Double?
    var updatedAt: Date?
    var problem: String?
    var alwaysAllowed = false
    var onFix: ((Point, Double, Date) -> Void)?
    var running = false
    static var activity = 0
    var inBackground = false
    func start(background: Bool) {
        running = true
        inBackground = background
        Self.activity += 1
    }
    func stop() {
        running = false
        inBackground = false
        point = nil
        accuracy = nil
        updatedAt = nil
    }
    func requestAlways() {}
    func simulate(_ point: Point, at time: Date, accuracy: Double = 10) {
        self.point = point
        self.accuracy = accuracy
        updatedAt = time
        onFix?(point, accuracy, time)
    }
}
@MainActor final class Chime {
    enum Cue { case start, finish, ping, message }
    func play(_ cue: Cue) {}
}
@MainActor enum Archive {
    static var cache: SavePoint?
    static func clear() { cache = nil }
    static func write(_ save: SavePoint) throws { cache = save }
    static func load() -> SavePoint? { cache }
}
@MainActor final class GameLink {
    static var instances: [GameLink] = []
    static var buffer: [(GameLink, Data, String)] = []
    let user: String
    var onIdentity: ((String, Bool) -> Void)?
    var onPeers: ((Set<String>) -> Void)?
    var onData: ((Data, String) -> Void)?
    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?
    init() {
        user = "player\(GameLink.instances.count)"
        GameLink.instances.append(self)
    }
    func setHosting(_ b: Bool) {}
    func send(_ data: Data, to id: String) {
        if let target = Self.instances.first(where: { $0.user == id }) { Self.buffer.append((target, data, user)) }
    }
    var delayIdentity = false
    func connect(code: String, hosting: Bool) {
        if !delayIdentity { onIdentity?(user, true) }
    }
    static func connectPeers() {
        for link in instances {
            link.onPeers?(Set(instances.map(\.user)).subtracting([link.user]))
        }
        drain()
    }
    static func drain() {
        while !buffer.isEmpty {
            let next = buffer.removeFirst()
            next.0.onData?(next.1, next.2)
        }
    }
    func stop(flushing: Bool = false) {}
    func resume() {}
}
@main
struct Harness {
    @MainActor static func main() {
        var date = Date(timeIntervalSince1970: 1_750_000_000)
        let host = Session { date }
        verifyPractice(host)
        host.name = "Alice"
        host.haptics = false
        host.keepAwake = true
        host.sounds = true
        let client = Session { date }
        precondition(client.name == "Alice" && !client.haptics && client.keepAwake && client.sounds)
        let point = Point(latitude: 51.5, longitude: 0)
        verifyLobby(host: host, client: client, point: point, at: date)
        let zone = host.room!.zone!
        host.perform(.start)
        GameLink.drain()
        precondition(host.sharing && client.sharing)
        precondition(!client.gps.inBackground)
        client.setBackground(true)
        precondition(client.gps.inBackground)
        host.gps.simulate(point, at: date)
        client.gps.simulate(point, at: date)
        GameLink.drain()
        host.tick()
        GameLink.drain()
        precondition(client.radar.ranges[host.me] == 10 && client.clues.latest[host.me] == 10)
        client.pauseSharing()
        GameLink.drain()
        precondition(!client.sharing && !client.gps.running && !client.background)
        precondition(client.radar == Radar() && client.clues == ClueHistory())
        client.gps.onFix?(point, 10, date)
        precondition(GameLink.buffer.isEmpty && client.point == nil)
        client.resumeSharing()
        precondition(client.sharing && client.gps.running && !client.gps.inBackground)
        // A fast restart can reconnect before the host has noticed a lost
        // route. Recovery must withdraw the previous process's cached fix.
        date.addTimeInterval(16)
        client.tick()
        GameLink.drain()
        client.gps.simulate(point, at: date)
        host.gps.simulate(point, at: date)
        GameLink.drain()
        host.tick()
        GameLink.drain()
        precondition(host.radar.ranges[client.me] == 10)
        GameLink.instances[1].onFailure?("Connection failed")
        client.start(restoring: true)
        GameLink.connectPeers()
        precondition(!client.sharing && !client.gps.running && host.radar.ranges[client.me] == nil)
        client.resumeSharing()
        // The host extends just before timeout, but the packet arrives after
        // the guest's deadline. The guest must opt back in, including when locked.
        client.setBackground(true)
        date = host.room!.endsAt!.addingTimeInterval(-1)
        host.perform(.extend)
        date.addTimeInterval(1)
        client.tick()
        precondition(!client.gps.running && !client.sharing && !client.background)
        client.resumeSharing()
        precondition(!client.gps.running)
        GameLink.drain()
        precondition(client.room?.endsAt == host.room?.endsAt && !client.gps.running)
        client.resumeSharing()
        precondition(client.gps.running && !client.background)
        host.perform(.finish)
        GameLink.drain()
        precondition(!host.gps.running && !client.gps.running && host.awaitingResult == 0)
        precondition(!client.background && !client.gps.inBackground)
        host.perform(.rematch)
        GameLink.drain()
        precondition(host.phase == .lobby && client.phase == .lobby)
        precondition(!host.sharing && !client.sharing && host.room?.zone == zone)
        precondition(host.player?.team == .hider && client.player?.team == .seeker)
        verifyCapture(host: host, seeker: client, at: date)
        client.leave()
        GameLink.drain()
        precondition(host.room!.players.count == 1)
        host.leave()
        host.start(plannedZone: Zone(points: []))
        precondition(host.room != nil && host.room?.zone == nil && host.error == nil)
        host.leave()
        verifyRecovery()
        print("Session integration passed")
    }

    @MainActor static func verifyPractice(_ host: Session) {
        host.rehearse()
        host.checkIn()
        host.perform(.start)
        precondition(host.phase == .hide && host.room?.active == true && !host.gps.running)
        host.step(north: 10, east: 0)
        precondition(!host.steering)
        host.leave()
        host.rehearse()
        host.perform(.team("bot-1", .seeker))
        host.perform(.team(host.me, .hider))
        host.checkIn()
        host.perform(.start)
        let before = host.point
        host.step(north: 10, east: 0)
        precondition(host.steering && host.point != before && !host.gps.running)
        host.leave()
        precondition(!host.steering && Archive.cache == nil)
    }

    @MainActor static func verifyLobby(host: Session, client: Session, point: Point, at date: Date) {
        let planned = Zone.circle(center: point, radius: 400)
        let otherZone = Zone.circle(center: point, radius: 200)
        host.start(plannedZone: planned)
        precondition(host.saved?.room.zone == planned && host.room?.zone == planned)
        client.name = "Bob"
        client.start(code: host.room!.code, plannedZone: otherZone)
        GameLink.connectPeers()
        precondition(client.room == host.room && host.room?.players.count == 2)
        precondition(client.room?.zone == planned && Positioning.activity == 0)
        host.perform(.zone(otherZone))
        let setup = host.room!.setupID
        GameLink.instances[0].onIdentity?(host.me, false)
        GameLink.drain()
        precondition(host.room?.setupID == setup && client.room?.zone == otherZone)
        precondition(host.player?.canChat == false && Positioning.activity == 0)
        // A map search or a recenter request alone cannot mark the host ready.
        host.gps.start(background: false)
        host.gps.simulate(point, at: date)
        host.editorClosed()
        precondition(!host.gps.running && host.point == nil && !host.sharing && GameLink.buffer.isEmpty)
        host.checkIn()
        client.checkIn()
        precondition(host.gps.running && client.gps.running)
        host.gps.simulate(point, at: date.addingTimeInterval(-21))
        host.gps.simulate(point, at: date, accuracy: 51)
        host.gps.simulate(Point(latitude: 50, longitude: 0), at: date)
        precondition(host.checkingIn && !host.sharing)
        host.gps.simulate(point, at: date)
        client.gps.simulate(point, at: date)
        // Cancel while both the original request and its response are in flight.
        precondition(client.pending == 1 && client.player?.ready == false && client.sharing)
        client.checkIn()
        precondition(client.withdrawingReadiness && !client.sharing && !client.gps.running)
        GameLink.drain()
        precondition(client.player?.ready == false && client.pending == 0 && !client.gps.running)
        client.checkIn()
        client.gps.simulate(point, at: date)
        GameLink.drain()
        precondition(host.room!.startProblem == nil)
        GameLink.instances[1].onPeers?([])
        client.checkIn()
        precondition(client.offline && client.withdrawingReadiness && !client.gps.running)
        GameLink.connectPeers()
        client.tick()
        GameLink.drain()
        precondition(client.pending == 0 && client.player?.ready == false && !client.sharing)
        client.checkIn()
        client.gps.simulate(point, at: date)
        GameLink.drain()
        precondition(host.room!.startProblem == nil)
        host.perform(.rules(Rules(minutes: 1, headStart: 0)))
        GameLink.drain()
        precondition(!host.sharing && !client.sharing && !client.gps.running)
        for phone in [host, client] {
            phone.checkIn()
            phone.gps.simulate(point, at: date)
        }
        GameLink.drain()
        precondition(host.room!.startProblem == nil)
    }

    @MainActor static func verifyCapture(host: Session, seeker: Session, at date: Date) {
        let hider = Session { date }
        hider.name = "Casey"
        hider.start(code: host.room!.code)
        GameLink.connectPeers()
        for phone in [host, seeker, hider] {
            phone.checkIn()
            phone.gps.simulate(host.room!.zone!.center, at: date)
        }
        GameLink.drain()
        host.perform(.start)
        GameLink.drain()
        precondition(hider.sharing && host.sharing && !seeker.background)
        hider.setBackground(true)
        seeker.perform(.catchPlayer(hider.me))
        GameLink.drain()
        precondition(hider.player?.foundAt == date && hider.phase == .seek)
        precondition(!hider.gps.running && !hider.background && !hider.sharing)
        hider.resumeSharing()
        hider.checkIn()
        precondition(!hider.gps.running && hider.pending == 0 && host.gps.running)
        hider.leave()
        GameLink.drain()
        seeker.perform(.catchPlayer(host.me))
        GameLink.drain()
        precondition(host.room?.outcome == .caught && !host.gps.running && !seeker.gps.running)
        precondition(seeker.room?.finds(by: seeker.me).count == 2)
    }

    @MainActor static func verifyRecovery() {
        var date = Date(timeIntervalSince1970: 1_750_000_000)
        var game = Practice(name: "Alex", now: date)
        _ = game.submit(.ready(true), now: date)
        _ = game.submit(.start, now: date)
        let id = "player\(GameLink.instances.count)"
        var state = game.room
        state.players[0] = Player(id: id, name: "Alex", team: .seeker, canChat: true, ready: true)
        state.host = id
        Archive.cache = SavePoint(me: id, room: state, blocked: ["bot-1"], savedAt: date)
        let phone = Session { date }
        let link = GameLink.instances.last!
        phone.rehearse()
        phone.leave()
        precondition(Archive.cache?.room == state)
        link.delayIdentity = true
        phone.start(restoring: true)
        link.onIdentity?("another-account", true)
        precondition(phone.room == nil && !phone.connecting && phone.error != nil && Archive.cache?.room == state)
        phone.error = nil
        link.delayIdentity = false
        phone.start(restoring: true, plannedZone: .circle(center: Point(latitude: 51.5, longitude: 0), radius: 400))
        precondition(phone.blocked == ["bot-1"])
        precondition(phone.room?.id == state.id && phone.phase == .hide)
        precondition(phone.room?.zone == state.zone && phone.error == nil)
        precondition(!phone.sharing && !phone.gps.running)
        phone.resumeSharing()
        precondition(phone.sharing && phone.gps.running && !phone.gps.inBackground)
        phone.setBackground(true)
        link.onFailure?("Connection failed")
        precondition(!phone.gps.running && phone.saved?.room.id == state.id)
        phone.start(restoring: true)
        precondition(!phone.sharing && !phone.background && phone.room?.id == state.id)
        date = state.endsAt!
        phone.resume()
        precondition(phone.room?.outcome == .escaped && !phone.gps.running)
        link.onFailure?("Connection failed")
        // A valid save can expire while Game Center is still authenticating.
        link.delayIdentity = true
        phone.start(restoring: true)
        precondition(phone.connecting)
        date.addTimeInterval(30 * 60)
        link.onIdentity?(id, true)
        precondition(phone.room == nil && !phone.connecting && Archive.cache == nil && !phone.gps.running)
    }
}
