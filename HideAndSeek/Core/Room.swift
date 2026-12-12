import Foundation

enum RoomCode {
    static let alphabet = Array("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")

    static func make() -> String {
        String((0..<6).compactMap { _ in alphabet.randomElement() })
    }

    static func parse(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count == 6, trimmed.allSatisfy(\.isASCII) else { return nil }
        let code = trimmed.uppercased()
        return code.count == 6 && code.allSatisfy(alphabet.contains) ? code : nil
    }
}

enum Team: String, Codable, Sendable, CaseIterable {
    case hider, seeker

    var other: Self { self == .hider ? .seeker : .hider }
    var title: String { self == .hider ? "Hider" : "Seeker" }
}

struct Player: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    var team: Team
    var canChat: Bool
    var online = true
    var ready = false
    var foundAt: Date?
    var foundBy: String?
    // Only prior rounds. The current result is derived from the frozen standings.
    var previousScore: SeriesScore?

    static func clean(_ raw: String, limit: Int = 24) -> String {
        let safe = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return String(String(safe).trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit)).trimmingCharacters(
            in: .whitespacesAndNewlines)
    }
}

struct Rules: Codable, Equatable, Sendable {
    var minutes = 10
    var headStart = 60
    var ping = 15

    var valid: Bool {
        (1...120).contains(minutes) && (0...300).contains(headStart) && (5...60).contains(ping)
    }
}

struct Post: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let sender: String
    let name: String
    let team: Team?
    let text: String
    let sentAt: Date
}

struct Report: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let reporter: String
    let subject: String
    let name: String
    let excerpt: String
}

enum Outcome: String, Codable, Sendable {
    case caught, escaped, stopped, incomplete
    var title: String {
        switch self {
        case .caught: "Seekers win!"
        case .escaped: "Hiders win!"
        case .stopped: "Round ended"
        case .incomplete: "A team left"
        }
    }
}

enum Phase: Sendable { case lobby, hide, seek, finished }

enum Action: Codable, Equatable, Sendable {
    case rules(Rules)
    case zone(Zone)
    case team(String, Team)
    case shuffle(Int)
    case ready(Bool)
    case start
    case catchPlayer(String)
    case extend
    case finish
    case rematch
    case post(String, teamOnly: Bool)
    case report(String, UUID?)
    case dismiss(UUID)
    case remove(String)
    case leave
}

struct Room: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let code: String
    var host: String
    var epoch = 0
    var revision = 0
    var round = 1
    var setupID = UUID()
    var players: [Player]
    var banned: Set<String> = []
    var processed: [UUID] = []
    var rules = Rules()
    var zone: Zone?
    var searchAt: Date?
    var endsAt: Date?
    private(set) var outcome: Outcome?
    private(set) var standings: [Player] = []
    // Retain catch attribution until the rematch, even if someone leaves mid-search.
    // Older saved rounds did not track departures.
    private(set) var earlyExits: [Player]?
    var posts: [Post] = []
    var reports: [Report] = []
    var recentPosts: [String: [Date]] = [:]

    init(code: String, owner: String, name: String, canChat: Bool) {
        self.id = UUID()
        self.code = code
        host = owner
        players = [Player(id: owner, name: Player.clean(name), team: .seeker, canChat: canChat)]
    }

    func player(_ id: String) -> Player? { players.first { $0.id == id } }
    var hidden: [Player] { players.filter { $0.team == .hider && $0.foundAt == nil } }
    var seekers: [Player] { players.filter { $0.team == .seeker } }
    var active: Bool { searchAt != nil && outcome == nil }

    func phase(at date: Date) -> Phase {
        if outcome != nil { return .finished }
        guard let searchAt else { return .lobby }
        return date < searchAt ? .hide : .seek
    }

    var startProblem: String? {
        if players.count < 2 { return "Invite at least one friend." }
        if zone == nil { return "Choose a play area." }
        if seekers.isEmpty || hidden.isEmpty { return "Each team needs at least one player." }
        if players.contains(where: { !$0.online }) { return "Waiting for players to reconnect." }
        if players.contains(where: { !$0.ready }) { return "Everyone needs to ready up." }
        return nil
    }

    func projected(for id: String) -> Self {
        var copy = self
        if id != host {
            copy.reports.removeAll()
            copy.recentPosts.removeAll()
        }
        guard let reader = player(id), reader.canChat else {
            copy.posts.removeAll()
            copy.reports = copy.reports.map {
                Report(
                    id: $0.id, reporter: $0.reporter, subject: $0.subject, name: $0.name, excerpt: "Player reported")
            }
            return copy
        }
        copy.posts.removeAll { $0.team != nil && $0.team != reader.team }
        return copy
    }

    // Fresh admissions are confined to the lobby. Rejoining the same seat
    // doesn't rewrite its role, name, result, or prior moderation decisions.
    mutating func admit(_ id: String, name: String, canChat: Bool) -> String? {
        guard !banned.contains(id) else { return "You were removed from this room." }
        if let index = players.firstIndex(where: { $0.id == id }) {
            if !players[index].online || players[index].canChat != canChat {
                players[index].online = true
                players[index].canChat = canChat
                revision += 1
            }
            return nil
        }
        guard searchAt == nil else { return "This round has already started." }
        guard players.count < 8 else { return "This room has eight players." }
        let name = Player.clean(name)
        guard !id.isEmpty, id.utf8.count <= 80, !name.isEmpty, name.utf8.count <= 96 else {
            return "Choose a shorter player name."
        }
        guard !players.contains(where: { $0.name.lowercased() == name.lowercased() }) else {
            return "That name is taken. Try another."
        }
        players.append(Player(id: id, name: name, team: .hider, canChat: canChat))
        revision += 1
        return nil
    }

    mutating func disconnect(_ id: String) {
        guard let i = players.firstIndex(where: { $0.id == id && $0.online }) else { return }
        players[i].online = false
        if !active { players[i].ready = false }
        revision += 1
    }

    // A replacement host's clock can lag behind the previous host. Don't
    // put new catches or the finish before a find we've already confirmed.
    private func eventTime(_ date: Date) -> Date {
        max(date, roundRoster.compactMap(\.foundAt).max() ?? date)
    }

    private mutating func finish(_ result: Outcome, at end: Date) {
        // Leaving the results screen must not rewrite everyone else's scores.
        standings = players
        outcome = result
        endsAt = max(eventTime(end), searchAt?.addingTimeInterval(-Double(rules.headStart)) ?? end)
    }

    mutating func expire(at now: Date) {
        if active, let end = endsAt, end <= now {
            finish(.escaped, at: end)
            revision += 1
        }
    }

    private mutating func resetReadiness() {
        setupID = UUID()
        for i in players.indices { players[i].ready = false }
    }

    private mutating func changeTeams() {
        posts.removeAll { $0.team != nil }
        resetReadiness()
    }

    mutating func apply(_ action: Action, from id: String, at now: Date, token: UUID = UUID()) -> String? {
        expire(at: now)
        guard let index = players.firstIndex(where: { $0.id == id && $0.online }) else {
            return "Reconnect to the room first."
        }
        let actor = players[index]
        let lobby = phase(at: now) == .lobby
        let manages = id == host
        let refused = "That action isn’t available right now."
        guard !posts.contains(where: { $0.id == token }), !reports.contains(where: { $0.id == token }) else {
            return refused
        }
        switch action {
        case .rules(let value):
            guard manages, value.valid,
                lobby || (active && rules.minutes == value.minutes && rules.headStart == value.headStart)
            else { return refused }
            if lobby && rules != value { resetReadiness() }
            rules = value
        case .zone(let value):
            guard manages, lobby else { return refused }
            if let error = value.validationError { return error }
            zone = value
            resetReadiness()
        case .team(let target, let team):
            guard manages, lobby, let i = players.firstIndex(where: { $0.id == target }) else { return refused }
            players[i].team = team
            changeTeams()
        case .shuffle(let count):
            guard manages, lobby, count > 0, count < players.count else { return refused }
            let selected = Set(players.indices.shuffled().prefix(count))
            for i in players.indices { players[i].team = selected.contains(i) ? .seeker : .hider }
            changeTeams()
        case .ready(let ready):
            guard lobby else { return refused }
            players[index].ready = ready
        case .start:
            guard manages, lobby else { return refused }
            if let problem = startProblem { return problem }
            let start = now.addingTimeInterval(Double(rules.headStart))
            earlyExits = []
            searchAt = start
            endsAt = start.addingTimeInterval(Double(rules.minutes * 60))
        case .catchPlayer(let target):
            guard phase(at: now) == .seek, actor.team == .seeker,
                let i = players.firstIndex(where: { $0.id == target && $0.team == .hider && $0.foundAt == nil })
            else { return refused }
            players[i].foundAt = eventTime(now)
            players[i].foundBy = id
            if hidden.isEmpty { finish(.caught, at: now) }
        case .extend:
            guard manages, active, let end = endsAt, let start = searchAt,
                end.timeIntervalSince(start) <= 115 * 60
            else { return refused }
            endsAt = end.addingTimeInterval(300)
        case .finish:
            guard manages, active else { return refused }
            finish(.stopped, at: now)
        case .rematch:
            guard manages, outcome != nil, round < 1_000_000 else { return refused }
            let scores = series
            for i in players.indices {
                players[i].previousScore = scores.first(where: { $0.id == players[i].id })?.score
                players[i].foundAt = nil
                players[i].foundBy = nil
                players[i].team = players[i].team.other
            }
            searchAt = nil
            endsAt = nil
            outcome = nil
            standings.removeAll()
            earlyExits = nil
            round += 1
            changeTeams()
        case .post(let body, let teamOnly):
            let message = Player.clean(body, limit: 280)
            guard actor.canChat, !message.isEmpty, message.utf8.count <= 560,
                !teamOnly || active
            else { return "Message unavailable or too long." }
            let recent = (recentPosts[id] ?? []).filter { now.timeIntervalSince($0) < 4 }
            if recent.count >= 5 {
                return "Slow down for a moment."
            }
            recentPosts[id] = recent + [now]
            posts.append(
                Post(
                    id: token, sender: id, name: actor.name, team: teamOnly ? actor.team : nil,
                    text: message, sentAt: now))
            posts = Array(posts.suffix(32))
        case .report(let target, let postID):
            guard id != target, let subject = player(target) else { return refused }
            let excerpt = projected(for: id).posts.first { $0.sender == target && $0.id == postID }?.text
            reports.removeAll { $0.reporter == id && $0.subject == target }
            reports.append(
                Report(
                    id: token, reporter: id, subject: target, name: subject.name,
                    excerpt: excerpt ?? "Player reported"))
            reports = Array(reports.suffix(12))
        case .dismiss(let reportID):
            guard manages else { return refused }
            reports.removeAll { $0.id == reportID }
        case .remove(let target):
            guard manages, target != host, player(target) != nil, banned.count < 64 else { return refused }
            banned.insert(target)
            depart(target, at: now)
        case .leave:
            guard !manages else { return refused }
            depart(id, at: now)
        }
        revision += 1
        return nil
    }

    private mutating func depart(_ target: String, at now: Date) {
        if active, let player = player(target) { earlyExits?.append(player) }
        players.removeAll { $0.id == target }
        recentPosts[target] = nil
        if active && (seekers.isEmpty || hidden.isEmpty) {
            finish(.incomplete, at: now)
        }
    }
}
