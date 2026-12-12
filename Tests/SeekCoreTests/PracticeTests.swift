import XCTest

@testable import SeekCore

final class PracticeTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func after(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(seconds) }

    private func start(_ game: inout Practice, at date: Date) {
        XCTAssertNil(game.submit(.ready(true), now: date))
        XCTAssertNil(game.submit(.start, now: date))
    }

    func testOfflineLobbyHandlesBotNameCollisionAndOnlyReadiesBots() throws {
        let game = Practice(name: "  sCoUt ", now: now)
        XCTAssertEqual(game.room.host, "me")
        XCTAssertEqual(game.room.player("me")?.name, "sCoUt")
        XCTAssertEqual(game.room.players.count, 4)
        XCTAssertEqual(Set(game.room.players.map { $0.name.lowercased() }).count, 4)
        XCTAssertEqual(game.room.seekers.count, 2)
        XCTAssertEqual(game.room.hidden.count, 2)
        XCTAssertEqual(game.room.players.filter { !$0.ready }.map(\.id), ["me"])
        XCTAssertEqual(game.room.phase(at: now), .lobby)
        let zone = try XCTUnwrap(game.room.zone)
        XCTAssertNil(zone.validationError)
        let fix = try XCTUnwrap(game.fix)
        XCTAssertTrue(fix.usable(at: now))
        XCTAssertTrue(zone.contains(fix.point))
        XCTAssertEqual(game.radar, Radar())
    }

    func testSeekerUsesLiveCountdownRadarAndManualCatches() throws {
        var game = Practice(name: "Ari", now: now)
        let targets = game.room.hidden.map(\.id)
        XCTAssertNotNil(game.submit(.start, now: now))
        start(&game, at: now)
        XCTAssertEqual(game.room.searchAt, after(10))
        XCTAssertEqual(game.room.endsAt, after(70))
        XCTAssertEqual(game.radar.allies.count, 1)
        XCTAssertTrue(game.radar.ranges.isEmpty)
        XCTAssertNotNil(game.submit(.catchPlayer(targets[0]), now: after(9)))
        game.tick(now: after(10))
        let ally = try XCTUnwrap(game.radar.allies.values.first)
        XCTAssertEqual(Set(game.radar.ranges.keys), Set(targets))
        XCTAssertTrue(game.radar.ranges.values.allSatisfy { $0 > 10 && $0 % 10 == 0 })
        game.tick(now: after(14))
        XCTAssertNotEqual(game.radar.allies.values.first?.point, ally.point)
        XCTAssertEqual(game.radar.pingAt, after(10))
        game.tick(now: after(15))
        XCTAssertEqual(game.radar.pingAt, after(15))
        XCTAssertNil(game.submit(.catchPlayer(targets[0]), now: after(15)))
        XCTAssertNil(game.radar.ranges[targets[0]])
        XCTAssertEqual(game.room.player(targets[0])?.foundBy, "me")
        XCTAssertNil(game.submit(.catchPlayer(targets[1]), now: after(16)))
        XCTAssertEqual(game.room.outcome, .caught)
        XCTAssertNil(game.fix)
        XCTAssertEqual(game.radar, Radar())
    }

    func testShuffleRuleChangesAndRematchRespectLobbyReadiness() {
        var game = Practice(name: "Alex", now: now)
        XCTAssertNil(game.submit(.shuffle(1), now: now))
        XCTAssertEqual(game.room.seekers.count, 1)
        XCTAssertNil(game.submit(.ready(true), now: now))
        XCTAssertNil(game.submit(.rules(Rules(minutes: 2, headStart: 0, ping: 10)), now: now))
        XCTAssertEqual(game.room.players.filter { !$0.ready }.map(\.id), ["me"])
        let role = game.room.player("me")?.team
        start(&game, at: now)
        XCTAssertEqual(game.room.phase(at: now), .seek)
        XCTAssertNil(game.submit(.finish, now: after(3)))
        XCTAssertNil(game.submit(.rematch, now: after(4)))
        XCTAssertEqual(game.room.round, 2)
        XCTAssertEqual(game.room.player("me")?.team, role?.other)
        XCTAssertEqual(game.room.players.filter { !$0.ready }.map(\.id), ["me"])
        XCTAssertEqual(game.radar, Radar())
        XCTAssertTrue(game.room.posts.allSatisfy { $0.team == nil })
    }

    func testHidersCanEscapeOrGetCaughtDuringOvertime() {
        var game = Practice(name: "Sam", now: now)
        XCTAssertNil(game.submit(.team("me", .hider), now: now))
        start(&game, at: now)
        let initial = game.fix?.point
        game.tick(now: after(5))
        XCTAssertNotEqual(initial, game.fix?.point)
        XCTAssertTrue(game.radar.ranges.isEmpty)
        game.tick(now: after(31))
        XCTAssertEqual(game.room.hidden.count, 2)
        XCTAssertEqual(game.radar.allies.count, 1)
        XCTAssertEqual(game.radar.ranges.count, 1)
        game.tick(now: after(59))
        XCTAssertEqual(game.room.hidden.map(\.id), ["me"])
        var overtime = game
        game.tick(now: after(70))
        XCTAssertEqual(game.room.outcome, .escaped)
        XCTAssertEqual(game.radar, Radar())
        XCTAssertNil(overtime.submit(.extend, now: after(60)))
        overtime.tick(now: after(86))
        XCTAssertEqual(overtime.room.outcome, .caught)
        XCTAssertEqual(overtime.room.player("me")?.foundBy, overtime.room.seekers.first?.id)
    }

    func testBotMessagesAreSparseAndTeamPrivate() throws {
        var game = Practice(name: "Min", now: now)
        start(&game, at: now)
        for second in 0...60 { game.tick(now: after(Double(second))) }
        XCTAssertEqual(game.room.posts.count, 3)
        let opponent = try XCTUnwrap(game.room.hidden.first)
        XCTAssertTrue(game.room.projected(for: opponent.id).posts.allSatisfy { $0.team == nil })
        XCTAssertTrue(game.room.projected(for: "me").posts.contains { $0.team == .seeker })
    }
}
