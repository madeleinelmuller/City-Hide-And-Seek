import XCTest

@testable import SeekCore

final class SeriesTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func lobby() -> Room {
        var room = Room(code: "ABC234", owner: "host", name: "Sam", canChat: true)
        for id in ["lee", "bo", "ada"] {
            XCTAssertNil(room.admit(id, name: id.capitalized, canChat: true))
        }
        room.zone = .circle(center: Point(latitude: 37, longitude: -122), radius: 300)
        room.rules = Rules(minutes: 1, headStart: 10, ping: 5)
        XCTAssertNil(room.apply(.team("lee", .seeker), from: "host", at: now))
        return room
    }

    private func start(_ room: inout Room, at date: Date) throws -> Date {
        for member in room.players {
            XCTAssertNil(room.apply(.ready(true), from: member.id, at: date))
        }
        XCTAssertNil(room.apply(.start, from: room.host, at: date))
        XCTAssertTrue(room.validSeries)
        return try XCTUnwrap(room.searchAt)
    }

    func testCatchesUseSearchClockAndTeamWinsShareRank() throws {
        var room = lobby()
        let start = try start(&room, at: now)
        XCTAssertNil(room.apply(.catchPlayer("ada"), from: "lee", at: start.addingTimeInterval(1.7)))
        XCTAssertTrue(room.series.allSatisfy { $0.score == SeriesScore() })
        let last = start.addingTimeInterval(22)
        XCTAssertNil(room.apply(.catchPlayer("bo"), from: "lee", at: last))
        XCTAssertTrue(room.validSeries)
        XCTAssertEqual(room.hiderResults.map(\.id), ["ada", "bo"])
        XCTAssertEqual(room.hiderResults.map { room.searchSeconds(until: $0.foundAt) }, [1, 22])
        XCTAssertEqual(room.searchSeconds(until: room.endsAt), 22)
        XCTAssertEqual(room.series.map(\.rank), [1, 1, 3, 3])
        XCTAssertEqual(
            room.series.map(\.score),
            [
                SeriesScore(wins: 1, rounds: 1), SeriesScore(wins: 1, rounds: 1, finds: 2),
                SeriesScore(rounds: 1), SeriesScore(rounds: 1),
            ])
        let final = room.series
        room.expire(at: last.addingTimeInterval(3600))
        XCTAssertNotNil(room.apply(.finish, from: "host", at: last))
        XCTAssertNil(room.apply(.leave, from: "lee", at: last))
        room.disconnect("bo")
        XCTAssertNil(room.admit("bo", name: "Renamed", canChat: false))
        XCTAssertTrue(room.validSeries)
        XCTAssertEqual(room.series, final)
        XCTAssertEqual(room.hiderResults.first?.foundBy, "lee")
        XCTAssertNil(room.apply(.rematch, from: "host", at: last))
        XCTAssertEqual(room.series.map(\.id), ["host", "bo", "ada"])
        XCTAssertNil(room.admit("replacement", name: "Lee", canChat: true))
        XCTAssertEqual(room.series.last?.score, SeriesScore())
        XCTAssertTrue(room.validSeries)
    }

    func testOnlyHiddenFinishersEarnAnEscapeAndRematchCarriesIndividualTotals() throws {
        var room = lobby()
        let start = try start(&room, at: now)
        XCTAssertNil(room.apply(.catchPlayer("ada"), from: "host", at: start))
        XCTAssertNil(room.apply(.extend, from: "host", at: start))
        let end = start.addingTimeInterval(360)
        room.expire(at: end.addingTimeInterval(100))
        XCTAssertTrue(room.validSeries)
        XCTAssertEqual(room.searchSeconds(until: room.endsAt), 360)
        XCTAssertEqual(room.series.map(\.id), ["bo", "ada", "host", "lee"])
        XCTAssertEqual(
            room.series.map(\.score),
            [
                SeriesScore(wins: 1, rounds: 1, escapes: 1), SeriesScore(wins: 1, rounds: 1),
                SeriesScore(rounds: 1, finds: 1), SeriesScore(rounds: 1),
            ])
        let first = room.series.map(\.score)
        XCTAssertNil(room.apply(.rematch, from: "host", at: end))
        XCTAssertEqual(room.series.map(\.score), first)
        XCTAssertTrue(room.hiderResults.isEmpty)
        let next = try self.start(&room, at: end)
        XCTAssertNil(room.apply(.catchPlayer("host"), from: "bo", at: next))
        XCTAssertNil(room.apply(.catchPlayer("lee"), from: "ada", at: next))
        XCTAssertTrue(room.validSeries)
        XCTAssertEqual(
            room.series.map(\.score),
            [
                SeriesScore(wins: 2, rounds: 2, finds: 1, escapes: 1), SeriesScore(wins: 2, rounds: 2, finds: 1),
                SeriesScore(rounds: 2, finds: 1), SeriesScore(rounds: 2),
            ])
    }

    func testInterruptedRoundsNeverChangeTheSeries() throws {
        var room = lobby()
        _ = try start(&room, at: now)
        let end = try XCTUnwrap(room.endsAt)
        room.expire(at: end)
        XCTAssertNil(room.apply(.rematch, from: "host", at: end))
        let scores = room.series.map(\.score)
        let start = try start(&room, at: end)
        var stopped = room
        XCTAssertNil(stopped.apply(.finish, from: "host", at: end))
        XCTAssertTrue(stopped.validSeries)
        XCTAssertEqual(stopped.searchSeconds(until: stopped.endsAt), 0)
        XCTAssertEqual(stopped.series.map(\.score), scores)
        XCTAssertNil(room.apply(.catchPlayer("host"), from: "bo", at: start))
        stopped = room
        XCTAssertNil(stopped.apply(.finish, from: "host", at: start))
        XCTAssertEqual(stopped.series.map(\.score), scores)
        XCTAssertNil(room.apply(.leave, from: "lee", at: start))
        XCTAssertTrue(room.validSeries)
        XCTAssertEqual(room.outcome, .incomplete)
        XCTAssertEqual(room.series.map(\.score), Array(scores.prefix(3)))
        XCTAssertNil(room.apply(.rematch, from: "host", at: start))
        XCTAssertEqual(room.series.map(\.score), Array(scores.prefix(3)))
        XCTAssertTrue(room.validSeries)
    }

    func testLeavingMidRoundPreservesAttributionWithoutInventingEscapes() throws {
        var room = lobby()
        let start = try start(&room, at: now)
        var leftEarly = room
        XCTAssertNil(leftEarly.apply(.remove("ada"), from: "host", at: start))
        leftEarly.expire(at: start.addingTimeInterval(60))
        XCTAssertEqual(leftEarly.hiderResults.map(\.id), ["bo"])
        XCTAssertTrue(leftEarly.validSeries)
        XCTAssertNil(room.apply(.catchPlayer("bo"), from: "lee", at: start))
        XCTAssertNil(room.apply(.leave, from: "bo", at: start))
        XCTAssertTrue(room.validSeries)
        var lostSeeker = room
        XCTAssertNil(lostSeeker.apply(.leave, from: "lee", at: start))
        lostSeeker.expire(at: start.addingTimeInterval(60))
        XCTAssertTrue(lostSeeker.validSeries)
        XCTAssertEqual(lostSeeker.roundRoster.first { $0.id == "lee" }?.name, "Lee")
        XCTAssertEqual(lostSeeker.hiderResults.first?.foundBy, "lee")
        XCTAssertNil(room.apply(.catchPlayer("ada"), from: "lee", at: start))
        XCTAssertEqual(room.series.first { $0.id == "lee" }?.score.finds, 2)
        XCTAssertTrue(room.validSeries)
        XCTAssertNil(room.apply(.rematch, from: "host", at: start))
        XCTAssertNil(room.earlyExits)
        XCTAssertEqual(room.player("lee")?.previousScore?.finds, 2)
    }

    func testReplacementHostCannotFinishBeforeAnEarlierCatch() throws {
        var room = lobby()
        let start = try start(&room, at: now)
        let catchTime = start.addingTimeInterval(25)
        XCTAssertNil(room.apply(.catchPlayer("bo"), from: "host", at: catchTime))
        room.host = "lee"
        let laggingTime = start.addingTimeInterval(23)
        XCTAssertNil(room.apply(.leave, from: "host", at: laggingTime))
        XCTAssertNil(room.apply(.leave, from: "bo", at: laggingTime))
        XCTAssertNil(room.apply(.catchPlayer("ada"), from: "lee", at: laggingTime))
        XCTAssertEqual(room.endsAt, catchTime)
        XCTAssertEqual(room.player("ada")?.foundAt, catchTime)
        XCTAssertTrue(room.valid(for: "lee"))
    }

    func testPriorVersionRecoveryAndWireReplayScoreExactlyOnce() throws {
        var room = lobby()
        let start = try start(&room, at: now)
        XCTAssertNil(room.apply(.catchPlayer("ada"), from: "host", at: start))
        XCTAssertNil(room.apply(.catchPlayer("bo"), from: "host", at: start))
        // A first round has no previousScore keys. Remove the other new field too.
        let data = try JSONEncoder().encode(room)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["earlyExits"] = nil
        let legacy = try JSONDecoder().decode(Room.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertTrue(legacy.validSeries)
        XCTAssertEqual(legacy.series, room.series)
        XCTAssertNil(room.apply(.rematch, from: "host", at: start))
        let next = try self.start(&room, at: start)
        room.expire(at: next.addingTimeInterval(60))
        let packet = try Wire.encode(.handoff(room))
        guard case .handoff(let copy) = Wire.decode(packet) else { return XCTFail("Missing scores") }
        XCTAssertTrue(copy.validSeries)
        let restored = Relay(
            me: "host", name: "Sam", canChat: true, code: room.code, hosting: true,
            restore: copy, now: next.addingTimeInterval(61))
        XCTAssertEqual(restored.room?.series, room.series)
        XCTAssertEqual(restored.room?.series.first?.score, SeriesScore(wins: 2, rounds: 2, finds: 2, escapes: 1))
    }

    func testRejectsMalformedTotalsAttributionAndRewrittenFinals() throws {
        var room = lobby()
        room.round = 3
        for score in [
            SeriesScore(wins: -1), SeriesScore(wins: 3, rounds: 2), SeriesScore(rounds: Int.max),
            SeriesScore(rounds: -1), SeriesScore(rounds: 1, finds: Int.max),
            SeriesScore(wins: 1, rounds: 1, finds: 1, escapes: 1), SeriesScore(rounds: 1, escapes: 1),
        ] {
            var bad = room
            bad.players[0].previousScore = score
            XCTAssertFalse(bad.validSeries)
        }
        let start = try start(&room, at: now)
        XCTAssertNil(room.apply(.catchPlayer("bo"), from: "host", at: start))
        for finder in [nil, "ada", "bo", "unknown", ""] as [String?] {
            var bad = room
            bad.players[2].foundBy = finder
            XCTAssertFalse(bad.validSeries)
        }
        for date in [nil, now, room.endsAt, Date.distantFuture] {
            var bad = room
            bad.players[2].foundAt = date
            XCTAssertFalse(bad.validSeries)
        }
        XCTAssertNil(room.apply(.finish, from: "host", at: start))
        XCTAssertTrue(room.validSeries)
        room.players[2].foundBy = "lee"
        XCTAssertFalse(room.validSeries)
    }

    func testEightSeatPayloadStaysBoundedAfterManyRematches() throws {
        var room = lobby()
        for id in ["one", "two", "three", "four"] {
            XCTAssertNil(room.admit(id, name: id, canChat: true))
        }
        var date = now
        var firstSize = 0
        for index in 1...100 {
            let start = try self.start(&room, at: date)
            date = start.addingTimeInterval(60)
            room.expire(at: date)
            XCTAssertTrue(room.validSeries)
            XCTAssertEqual(room.series.count, 8)
            XCTAssertTrue(room.series.allSatisfy { $0.score.rounds == index })
            let size = try Wire.encode(.state(room)).count
            if index == 2 { firstSize = size }
            if index > 2 { XCTAssertLessThan(size, firstSize + 256) }
            XCTAssertNil(room.apply(.rematch, from: room.host, at: date))
        }
    }
}
