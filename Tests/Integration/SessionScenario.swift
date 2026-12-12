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
    }
    func requestAlways() {}
    func simulate(_ point: Point) {
        self.point = point
        accuracy = 10
        updatedAt = .now
        onFix?(point, 10, .now)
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
    func connect(code: String, hosting: Bool) { onIdentity?(user, true) }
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
        let host = Session()
        let client = Session()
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
        host.name = "Alice"
        host.start()
        client.name = "Bob"
        client.start(code: host.room!.code)
        for link in GameLink.instances {
            link.onPeers?(Set(GameLink.instances.map(\.user)).subtracting([link.user]))
        }
        GameLink.drain()
        precondition(client.room == host.room && host.room?.players.count == 2)
        let point = Point(latitude: 51.5, longitude: 0)
        host.perform(.zone(.circle(center: point, radius: 400)))
        GameLink.drain()
        precondition(Positioning.activity == 0)
        host.checkIn()
        client.checkIn()
        precondition(host.gps.running && client.gps.running)
        host.gps.simulate(Point(latitude: 50, longitude: 0))
        precondition(host.checkingIn && !host.sharing)
        host.gps.simulate(point)
        client.gps.simulate(point)
        GameLink.drain()
        precondition(host.room!.startProblem == nil)
        host.perform(.rules(Rules(minutes: 5)))
        GameLink.drain()
        precondition(!host.sharing && !client.sharing && !client.gps.running)
        for phone in [host, client] {
            phone.checkIn()
            phone.gps.simulate(point)
        }
        GameLink.drain()
        precondition(host.room!.startProblem == nil)
        host.perform(.start)
        GameLink.drain()
        precondition(host.sharing && client.sharing)
        precondition(!client.gps.inBackground)
        client.setBackground(true)
        precondition(client.gps.inBackground)
        host.gps.simulate(point)
        client.gps.simulate(point)
        GameLink.drain()
        client.pauseSharing()
        GameLink.drain()
        precondition(!client.sharing && !client.gps.running && !client.background)
        precondition(client.radar == Radar() && client.clues == ClueHistory())
        client.gps.simulate(point)
        precondition(GameLink.buffer.isEmpty)
        client.resumeSharing()
        precondition(client.sharing && client.gps.running && !client.gps.inBackground)
        host.perform(.finish)
        GameLink.drain()
        precondition(!host.gps.running && !client.gps.running && host.awaitingResult == 0)
        precondition(!client.background && !client.gps.inBackground)
        host.perform(.rematch)
        GameLink.drain()
        precondition(host.phase == .lobby && client.phase == .lobby)
        client.leave()
        GameLink.drain()
        precondition(host.room!.players.count == 1)
        host.leave()
        verifyRecovery()
        print("Session integration passed")
    }

    @MainActor static func verifyRecovery() {
        let date = Date()
        var game = Practice(name: "Alex", now: date)
        _ = game.submit(.ready(true), now: date)
        _ = game.submit(.start, now: date)
        let id = "player\(GameLink.instances.count)"
        var state = game.room
        state.players[0] = Player(id: id, name: "Alex", team: .seeker, canChat: true, ready: true)
        state.host = id
        Archive.cache = SavePoint(me: id, room: state, blocked: [], savedAt: date)
        let phone = Session()
        phone.start(restoring: true)
        precondition(phone.room?.id == state.id && phone.phase == .hide)
        precondition(!phone.sharing && !phone.gps.running)
        phone.resumeSharing()
        precondition(phone.sharing && phone.gps.running && !phone.gps.inBackground)
        phone.leave()
        precondition(phone.room == nil && Archive.cache == nil && !phone.gps.running)
    }
}
