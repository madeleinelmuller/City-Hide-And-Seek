import XCTest

@testable import SeekCore

final class ClueTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 803_000_000)

    func testComparesConsecutivePingsAndIgnoresAllyRefreshes() {
        var history = ClueHistory()
        let first = Radar(ranges: ["A": 80, "B": 10], pingAt: now)
        history.observe(first, interval: 15, now: now)
        XCTAssertNil(history.change(for: "A"))
        let later = now.addingTimeInterval(15)
        var second = Radar(ranges: ["A": 50, "B": 30], pingAt: later)
        history.observe(second, interval: 15, now: later)
        second.sampledAt = later.addingTimeInterval(2)
        history.observe(second, interval: 15, now: later.addingTimeInterval(2))
        XCTAssertEqual(history.change(for: "A"), -30)
        XCTAssertEqual(history.change(for: "B"), 20)
        history.observe(first, interval: 15, now: later)
        XCTAssertEqual(history.latest, second.ranges)
        history.observe(second, interval: 15, now: later.addingTimeInterval(25))
        XCTAssertEqual(history, ClueHistory())
    }

    func testReappearanceOrMissedPingDoesNotInventMovement() {
        var history = ClueHistory()
        let first = Radar(ranges: ["A": 30], pingAt: now)
        history.observe(first, interval: 15, now: now)
        let next = now.addingTimeInterval(15)
        history.observe(Radar(pingAt: next), interval: 15, now: next)
        let after = next.addingTimeInterval(15)
        history.observe(Radar(ranges: ["A": 50], pingAt: after), interval: 15, now: after)
        XCTAssertNil(history.change(for: "A"))
        let late = after.addingTimeInterval(32)
        history.observe(Radar(ranges: ["A": 90], pingAt: late), interval: 15, now: late)
        XCTAssertNil(history.change(for: "A"))
        history.observe(Radar(), interval: 15, now: late)
        XCTAssertEqual(history, ClueHistory())
    }

    func testEmptyFirstSampleDoesNotDelayTheOnlyClueOfAShortRound() throws {
        let center = Point(latitude: 51, longitude: -1)
        var room = Room(code: "ABC234", owner: "host", name: "Host", canChat: true)
        XCTAssertNil(room.admit("guest", name: "Guest", canChat: true))
        room.zone = .circle(center: center, radius: 100)
        room.rules = Rules(minutes: 1, headStart: 0, ping: 60)
        for player in room.players {
            XCTAssertNil(room.apply(.ready(true), from: player.id, at: now))
        }
        XCTAssertNil(room.apply(.start, from: "host", at: now))
        let seeker = try XCTUnwrap(room.player("host"))
        let fix = Fix(point: center, accuracy: 3, time: now)
        var radar = Radar()
        radar.refresh(for: seeker, room: room, fixes: ["host": fix], at: now)
        XCTAssertNil(radar.pingAt)
        let later = now.addingTimeInterval(2)
        radar.refresh(for: seeker, room: room, fixes: ["host": fix, "guest": fix], at: later)
        XCTAssertEqual(radar.pingAt, later)
        XCTAssertEqual(radar.ranges, ["guest": 10])
    }

    func testInvitationRoundTripAndStrictInput() throws {
        let invitation = try XCTUnwrap(Invitation(" abc234 "))
        XCTAssertEqual(invitation.code, "ABC234")
        XCTAssertEqual(Invitation(invitation.link), invitation)
        XCTAssertEqual(Invitation.pastedCode(invitation.message), invitation.code)
        let invalid = [
            invitation.link + "5", invitation.link + "/more", invitation.link + "?target=other",
            "cityhideandseek://join@another/ABC234", "cityhideandseek://join/%41BC234",
            "https://join/ABC234", "cityhideandseek://join/ＡBC234", "ABC12O",
            "Join my Hide & Seek game with code XYZ345\n\(invitation.link)",
        ]
        for input in invalid { XCTAssertNil(Invitation.pastedCode(input), input) }
    }
}
