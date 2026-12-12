import XCTest

@testable import SeekCore

final class RoomTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let zone = Zone.circle(center: Point(latitude: 37, longitude: -122), radius: 300)

    private func newRoom() -> Room {
        Room(code: "ABC234", owner: "host", name: "Alex", canChat: true)
    }

    private func readyLobby(_ guests: [String] = ["sam"], rules: Rules = Rules()) -> Room {
        var room = newRoom()
        for guest in guests {
            XCTAssertNil(room.admit(guest, name: guest.capitalized, canChat: true))
        }
        XCTAssertNil(room.apply(.zone(zone), from: "host", at: now))
        XCTAssertNil(room.apply(.rules(rules), from: "host", at: now))
        for player in room.players {
            XCTAssertNil(room.apply(.ready(true), from: player.id, at: now))
        }
        XCTAssertNil(room.startProblem)
        return room
    }

    private func running(_ guests: [String] = ["sam"], rules: Rules = Rules()) -> Room {
        var room = readyLobby(guests, rules: rules)
        XCTAssertNil(room.apply(.start, from: "host", at: now))
        return room
    }

    // A denial must not change replicated state, including its revision.
    private func assertRefused(
        _ actions: [Action], in room: Room, from id: String = "host", at date: Date? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for action in actions {
            var copy = room
            XCTAssertNotNil(copy.apply(action, from: id, at: date ?? now), "\(action)", file: file, line: line)
            XCTAssertEqual(copy, room, "\(action)", file: file, line: line)
        }
    }

    func testRoomCodesUseSixUnambiguousCharacters() {
        XCTAssertEqual(RoomCode.parse("  abc234\n"), "ABC234")
        // "ß2345" has six UTF-8 bytes and uppercases to the otherwise valid "SS2345".
        for invalid in ["", "ABC23", "ABC2345", "AB C23", "ABC012", "ABC2IO", "ABC-23", "ß2345"] {
            XCTAssertNil(RoomCode.parse(invalid))
        }
        for _ in 0..<20 {
            let code = RoomCode.make()
            XCTAssertEqual(code.count, 6)
            XCTAssertEqual(RoomCode.parse(code), code)
        }
    }

    func testAdmissionCleansNamesAndRejectsInvalidOrDuplicateSeats() {
        var room = newRoom()
        XCTAssertNil(room.admit("sam", name: "  Sa\u{0}m\n", canChat: true))
        XCTAssertEqual(room.player("sam")?.name, "Sam")
        XCTAssertEqual(room.player("sam")?.team, .hider)
        let initial = room
        for (id, name) in [
            ("", "Bo"), (String(repeating: "a", count: 81), "Bo"),
            ("bo", " \n\t"), ("bo", " saM "), ("bo", "ALEX"),
            ("bo", String(repeating: "🇫🇷", count: 13)),
        ] {
            XCTAssertNotNil(room.admit(id, name: name, canChat: true))
            XCTAssertEqual(room, initial)
        }
        XCTAssertNil(room.admit("bo", name: String(repeating: "b", count: 30), canChat: false))
        XCTAssertEqual(room.player("bo")?.name.count, 24)
    }

    func testRoomCapacityAndIdempotentRejoin() {
        var room = readyLobby(["a", "b", "c", "d", "e", "f", "g"])
        let initial = room
        XCTAssertNotNil(room.admit("h", name: "H", canChat: true))
        XCTAssertNil(room.admit("a", name: "New name", canChat: true))
        XCTAssertEqual(room, initial)
        room.disconnect("a")
        room.disconnect("a")
        room.disconnect("missing")
        XCTAssertEqual(room.revision, initial.revision + 1)
        XCTAssertEqual(room.player("a")?.ready, false)
        assertRefused([.ready(true), .post("test", teamOnly: false)], in: room, from: "a")
        XCTAssertNil(room.admit("a", name: "New name", canChat: false))
        XCTAssertEqual(room.players.count, 8)
        XCTAssertEqual(room.player("a")?.name, "A")
        XCTAssertEqual(room.player("a")?.canChat, false)
        XCTAssertEqual(room.player("a")?.online, true)
        XCTAssertEqual(room.revision, initial.revision + 2)
    }

    func testStartNeedsZoneTwoTeamsAndEveryoneOnlineAndReady() {
        var room = newRoom()
        XCTAssertEqual(room.phase(at: now), .lobby)
        assertRefused([.start], in: room)
        XCTAssertNil(room.admit("sam", name: "Sam", canChat: true))
        assertRefused([.start, .zone(Zone(points: []))], in: room)
        XCTAssertNil(room.apply(.zone(zone), from: "host", at: now))
        XCTAssertNil(room.apply(.ready(true), from: "host", at: now))
        assertRefused([.start], in: room)
        XCTAssertNil(room.apply(.ready(true), from: "sam", at: now))
        XCTAssertNil(room.startProblem)
        room.disconnect("sam")
        assertRefused([.start], in: room)
        XCTAssertNil(room.admit("sam", name: "Sam", canChat: true))
        XCTAssertNil(room.apply(.team("sam", .seeker), from: "host", at: now))
        for id in ["sam", "host"] {
            XCTAssertNil(room.apply(.ready(true), from: id, at: now))
        }
        assertRefused([.start], in: room)
    }

    func testOnlyHostMayManageRoom() {
        var room = readyLobby()
        assertRefused(
            [
                .rules(Rules(minutes: 5)), .zone(zone), .team("sam", .seeker), .shuffle(1),
                .start, .remove("sam"), .dismiss(UUID()),
            ], in: room, from: "sam")
        assertRefused([.ready(true), .leave], in: room, from: "outsider")
        assertRefused([.leave, .remove("host"), .remove("absent"), .team("absent", .hider)], in: room)
        XCTAssertNil(room.apply(.start, from: "host", at: now))
        assertRefused([.finish, .extend, .rules(Rules(ping: 30))], in: room, from: "sam")
        XCTAssertNil(room.apply(.finish, from: "host", at: now))
        assertRefused([.rematch], in: room, from: "sam")
    }

    func testRulesRejectOutOfRangeValuesAndLobbyChangesResetReadiness() {
        let room = readyLobby()
        assertRefused(
            [
                .rules(Rules(minutes: 0)), .rules(Rules(minutes: 121)),
                .rules(Rules(headStart: -1)), .rules(Rules(headStart: 301)),
                .rules(Rules(ping: 4)), .rules(Rules(ping: 61)), .shuffle(0), .shuffle(2),
            ], in: room)
        let changes: [Action] = [
            .rules(Rules(minutes: 1, headStart: 0, ping: 5)),
            .rules(Rules(minutes: 120, headStart: 300, ping: 60)),
            .team("host", .hider), .zone(.circle(center: zone.center, radius: 400)),
        ]
        for change in changes {
            var copy = room
            XCTAssertNil(copy.apply(change, from: "host", at: now))
            XCTAssertTrue(copy.players.allSatisfy { !$0.ready })
        }
        var group = readyLobby(["a", "b", "c", "d"])
        XCTAssertNil(group.apply(.shuffle(2), from: "host", at: now))
        XCTAssertEqual(group.seekers.count, 2)
        XCTAssertEqual(group.hidden.count, 3)
        XCTAssertTrue(group.players.allSatisfy { !$0.ready })
    }

    func testHeadStartAndSearchDeadlineUseHostClock() {
        var room = running(rules: Rules(minutes: 1, headStart: 20))
        let search = now.addingTimeInterval(20)
        let deadline = now.addingTimeInterval(80)
        XCTAssertEqual(room.searchAt, search)
        XCTAssertEqual(room.endsAt, deadline)
        XCTAssertEqual(room.phase(at: search.addingTimeInterval(-0.01)), .hide)
        assertRefused([.catchPlayer("sam")], in: room, at: search.addingTimeInterval(-0.01))
        XCTAssertEqual(room.phase(at: search), .seek)
        room.expire(at: deadline.addingTimeInterval(-0.01))
        XCTAssertTrue(room.active)
        let revision = room.revision
        XCTAssertNotNil(room.apply(.catchPlayer("sam"), from: "host", at: deadline))
        XCTAssertEqual(room.outcome, .escaped)
        XCTAssertEqual(room.phase(at: deadline), .finished)
        XCTAssertFalse(room.active)
        XCTAssertNil(room.player("sam")?.foundAt)
        room.expire(at: deadline.addingTimeInterval(10))
        XCTAssertEqual(room.revision, revision + 1)
    }

    func testOnlySeekersCanCatchEachHiderOnceAndLastCatchEndsRound() {
        var room = running(["sam", "bo"], rules: Rules(headStart: 0))
        XCTAssertEqual(room.phase(at: now), .seek)
        assertRefused([.catchPlayer("bo")], in: room, from: "sam")
        assertRefused([.catchPlayer("host"), .catchPlayer("missing")], in: room)
        XCTAssertNil(room.apply(.catchPlayer("sam"), from: "host", at: now))
        XCTAssertEqual(room.hidden.map(\.id), ["bo"])
        XCTAssertTrue(room.active)
        assertRefused([.catchPlayer("sam")], in: room)
        let last = now.addingTimeInterval(15)
        XCTAssertNil(room.apply(.catchPlayer("bo"), from: "host", at: last))
        XCTAssertEqual(room.player("bo")?.foundBy, "host")
        XCTAssertEqual(room.player("bo")?.foundAt, last)
        XCTAssertEqual(room.outcome, .caught)
        XCTAssertEqual(room.endsAt, last)
        assertRefused([.extend, .finish, .start, .ready(true)], in: room, at: last)
    }

    func testResultsStayIntactAsPlayersLeave() {
        var room = running(["sam", "bo"], rules: Rules(headStart: 0))
        XCTAssertNil(room.apply(.catchPlayer("sam"), from: "host", at: now))
        XCTAssertNil(room.apply(.finish, from: "host", at: now))
        let standings = room.players
        XCTAssertNil(room.apply(.leave, from: "sam", at: now))
        XCTAssertEqual(room.standings, standings)
        XCTAssertNil(room.player("sam"))
        XCTAssertTrue(room.valid(for: "bo"))
        XCTAssertNil(room.apply(.rematch, from: "host", at: now))
        XCTAssertTrue(room.standings.isEmpty)
    }

    func testHidingHostCannotCatchButGuestSeekerCan() {
        var room = readyLobby(["sam", "bo"], rules: Rules(headStart: 10))
        XCTAssertNil(room.apply(.team("host", .hider), from: "host", at: now))
        XCTAssertNil(room.apply(.team("sam", .seeker), from: "host", at: now))
        for player in room.players {
            XCTAssertNil(room.apply(.ready(true), from: player.id, at: now))
        }
        XCTAssertNil(room.apply(.start, from: "host", at: now))
        let search = now.addingTimeInterval(10)
        assertRefused([.catchPlayer("bo")], in: room, at: search)
        XCTAssertNil(room.apply(.catchPlayer("host"), from: "sam", at: search))
        XCTAssertEqual(room.player("host")?.foundBy, "sam")
        XCTAssertNil(room.apply(.leave, from: "sam", at: search))
        XCTAssertEqual(room.outcome, .incomplete)
    }

    func testActiveRulesAllowPingOnlyAndExtensionStopsAtTwoHours() {
        var room = running(rules: Rules(minutes: 115, headStart: 0))
        assertRefused(
            [
                .rules(Rules(minutes: 114, headStart: 0)), .rules(Rules(minutes: 115, headStart: 1)),
                .zone(zone), .shuffle(1), .team("sam", .seeker), .ready(false), .start, .rematch,
            ], in: room)
        let newRules = Rules(minutes: 115, headStart: 0, ping: 30)
        XCTAssertNil(room.apply(.rules(newRules), from: "host", at: now))
        XCTAssertEqual(room.rules, newRules)
        XCTAssertEqual(room.endsAt, now.addingTimeInterval(115 * 60))
        XCTAssertNil(room.apply(.extend, from: "host", at: now))
        XCTAssertEqual(room.endsAt, now.addingTimeInterval(120 * 60))
        assertRefused([.extend], in: room)
    }

    func testRejoiningDuringAndAfterPlayPreservesSeatAndResult() {
        var room = running(["sam", "bo"], rules: Rules(headStart: 0))
        XCTAssertNil(room.apply(.catchPlayer("sam"), from: "host", at: now))
        let seat = room.player("sam")
        room.disconnect("sam")
        XCTAssertTrue(room.active)
        XCTAssertNotNil(room.admit("guest", name: "Guest", canChat: true))
        XCTAssertNil(room.admit("sam", name: "New name", canChat: true))
        XCTAssertEqual(room.player("sam"), seat)
        room.disconnect("sam")
        let end = now.addingTimeInterval(10)
        XCTAssertNil(room.apply(.finish, from: "host", at: end))
        XCTAssertNotNil(room.admit("guest", name: "Guest", canChat: true))
        XCTAssertNil(room.admit("sam", name: "New name", canChat: true))
        XCTAssertEqual(room.player("sam"), seat)
        XCTAssertEqual(room.outcome, .stopped)
        XCTAssertEqual(room.endsAt, end)
    }

    func testRematchSwapsTeamsAndClearsRoundStateAndTeamPosts() {
        var room = running(rules: Rules(headStart: 0))
        XCTAssertNil(room.apply(.post("hello", teamOnly: false), from: "host", at: now))
        XCTAssertNil(room.apply(.post("private", teamOnly: true), from: "sam", at: now))
        XCTAssertNil(room.apply(.catchPlayer("sam"), from: "host", at: now))
        XCTAssertNil(room.apply(.rematch, from: "host", at: now))
        XCTAssertEqual(room.round, 2)
        XCTAssertEqual(room.phase(at: now), .lobby)
        XCTAssertNil(room.searchAt)
        XCTAssertNil(room.endsAt)
        XCTAssertNil(room.outcome)
        XCTAssertEqual(room.seekers.map(\.id), ["sam"])
        XCTAssertEqual(room.hidden.map(\.id), ["host"])
        XCTAssertTrue(room.players.allSatisfy { !$0.ready && $0.foundAt == nil && $0.foundBy == nil })
        XCTAssertEqual(room.posts.map(\.text), ["hello"])
        XCTAssertEqual(room.zone, zone)
        assertRefused([.start, .rematch], in: room)
    }

    func testLeavingAndRemovalEndPlayOnlyWhenTeamEmptiesAndBansPersist() {
        var room = running(["sam", "bo"])
        XCTAssertNil(room.apply(.leave, from: "sam", at: now))
        XCTAssertTrue(room.active)
        XCTAssertNil(room.player("sam"))
        XCTAssertNil(room.apply(.remove("bo"), from: "host", at: now))
        XCTAssertEqual(room.outcome, .incomplete)
        XCTAssertEqual(room.endsAt, now)
        XCTAssertNil(room.apply(.rematch, from: "host", at: now))
        XCTAssertNotNil(room.admit("bo", name: "Changed", canChat: true))
        XCTAssertNil(room.admit("sam", name: "Sam", canChat: true))
    }

    func testTeamChatAndReportVisibilityAreScopedToReader() throws {
        var room = running(["sam", "bo", "lee"])
        XCTAssertNil(room.admit("lee", name: "Lee", canChat: false))
        assertRefused([.post("hi", teamOnly: false)], in: room, from: "lee")
        let post = UUID()
        XCTAssertNil(room.apply(.post("all", teamOnly: false), from: "host", at: now))
        XCTAssertNil(room.apply(.post("seekers", teamOnly: true), from: "host", at: now))
        XCTAssertNil(room.apply(.post("hiders", teamOnly: true), from: "sam", at: now, token: post))
        XCTAssertNil(room.apply(.report("sam", post), from: "bo", at: now))
        XCTAssertEqual(room.projected(for: "host").posts.map(\.text), ["all", "seekers"])
        XCTAssertEqual(room.projected(for: "host").reports.first?.excerpt, "hiders")
        for reader in ["sam", "bo", "lee", "outsider"] {
            let data = try JSONEncoder().encode(room.projected(for: reader))
            let snapshot = try JSONDecoder().decode(Room.self, from: data)
            XCTAssertTrue(snapshot.reports.isEmpty)
            let expected = ["sam", "bo"].contains(reader) ? ["all", "hiders"] : []
            XCTAssertEqual(snapshot.posts.map(\.text), expected)
        }
    }

    func testReportsCannotQuoteHiddenPostsAndReplacePriorReportForSamePair() throws {
        var room = running(["sam", "bo"])
        let privateID = UUID()
        XCTAssertNil(room.apply(.post("secret", teamOnly: true), from: "host", at: now, token: privateID))
        assertRefused([.report("sam", nil), .report("unknown", nil)], in: room, from: "sam")
        XCTAssertNil(room.apply(.report("host", privateID), from: "sam", at: now))
        XCTAssertNotEqual(try XCTUnwrap(room.reports.first).excerpt, "secret")
        let publicID = UUID()
        XCTAssertNil(room.apply(.post("public", teamOnly: false), from: "host", at: now, token: publicID))
        XCTAssertNil(room.apply(.report("host", publicID), from: "sam", at: now))
        XCTAssertEqual(room.reports.map(\.excerpt), ["public"])
        let report = try XCTUnwrap(room.reports.first)
        assertRefused([.dismiss(report.id)], in: room, from: "sam")
        XCTAssertNil(room.apply(.dismiss(report.id), from: "host", at: now))
        XCTAssertTrue(room.reports.isEmpty)
    }

    func testRestrictedHostCanModerateWithoutReceivingChatExcerpts() throws {
        var room = running(["sam", "bo"])
        XCTAssertNil(room.admit("host", name: "Alex", canChat: false))
        let post = UUID()
        XCTAssertNil(room.apply(.post("sensitive", teamOnly: false), from: "sam", at: now, token: post))
        XCTAssertNil(room.apply(.report("sam", post), from: "bo", at: now))
        let projected = room.projected(for: "host")
        XCTAssertTrue(projected.posts.isEmpty)
        let report = try XCTUnwrap(projected.reports.first)
        XCTAssertEqual(report.subject, "sam")
        XCTAssertNotEqual(report.excerpt, "sensitive")
        XCTAssertNil(room.apply(.dismiss(report.id), from: "host", at: now))
        XCTAssertTrue(room.reports.isEmpty)
    }

    func testReportsKeepTheNewestTwelveDistinctComplaints() {
        var room = readyLobby(["sam", "bo", "lee", "mo"])
        var ids: [UUID] = []
        for reporter in room.players {
            for subject in room.players where subject.id != reporter.id {
                let token = UUID()
                XCTAssertNil(room.apply(.report(subject.id, nil), from: reporter.id, at: now, token: token))
                ids.append(token)
            }
        }
        XCTAssertEqual(room.reports.map(\.id), Array(ids.suffix(12)))
    }

    func testInterleavedChatDoesNotResetSenderLimit() {
        var room = readyLobby(["sam", "bo"])
        let message = Action.post("hello", teamOnly: false)
        for sender in ["host", "sam", "bo"] {
            for _ in 0..<5 {
                XCTAssertNil(room.apply(message, from: sender, at: now))
            }
        }
        assertRefused([message], in: room)
        XCTAssertNil(room.apply(message, from: "host", at: now.addingTimeInterval(4)))
    }

    func testChatCleansTextAndLimitsSizeRateAndHistory() {
        var room = readyLobby()
        assertRefused(
            [
                .post(" \t\n", teamOnly: false), .post("private", teamOnly: true),
                .post(String(repeating: "🐈", count: 141), teamOnly: false),
            ], in: room)
        XCTAssertNil(room.apply(.post(" h\u{0}i ", teamOnly: false), from: "host", at: now))
        XCTAssertEqual(room.posts.first?.text, "hi")
        for index in 1...4 {
            XCTAssertNil(room.apply(.post("\(index)", teamOnly: false), from: "host", at: now))
        }
        assertRefused([.post("spam", teamOnly: false)], in: room, at: now.addingTimeInterval(3.99))
        XCTAssertNil(room.apply(.post("ok", teamOnly: false), from: "sam", at: now))
        for index in 1...33 {
            let date = now.addingTimeInterval(Double(4 * index))
            XCTAssertNil(room.apply(.post("\(index)", teamOnly: false), from: "host", at: date))
        }
        XCTAssertEqual(room.posts.map(\.text), (2...33).map(String.init))
    }
}
