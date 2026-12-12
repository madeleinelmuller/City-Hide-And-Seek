import XCTest

@testable import SeekCore

final class DrillTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 2_000_000)

    private func after(_ seconds: Int) -> Date { now.addingTimeInterval(Double(seconds)) }

    private func start(_ game: inout Practice) {
        XCTAssertNil(game.submit(.ready(true), now: now))
        XCTAssertNil(game.submit(.start, now: now))
    }

    func testTakingControlRespectsCountdownAndResetsOnRematch() throws {
        var game = Practice(name: "Bo", now: now)
        let zone = try XCTUnwrap(game.room.zone)
        game.move(to: zone.points[0], now: now)
        XCTAssertFalse(game.isSteering)
        start(&game)
        game.move(north: 10, east: 0, now: after(9))
        XCTAssertFalse(game.isSteering)
        game.tick(now: after(10))
        let origin = try XCTUnwrap(game.fix?.point)
        game.move(north: .infinity, east: 0, now: after(10))
        game.move(to: Point(latitude: .nan, longitude: 0), now: after(10))
        XCTAssertFalse(game.isSteering)
        XCTAssertNil(game.catchRadius)
        game.move(north: 6, east: -8, now: after(11))
        let spot = try XCTUnwrap(game.fix?.point)
        XCTAssertTrue(game.isSteering)
        XCTAssertEqual(origin.distance(to: spot), 10, accuracy: 0.01)
        XCTAssertLessThan(spot.longitude, origin.longitude)
        XCTAssertGreaterThan(spot.latitude, origin.latitude)
        game.tick(now: after(17))
        XCTAssertEqual(game.fix?.point, spot)
        XCTAssertEqual(game.fix?.time, after(17))

        XCTAssertNil(game.submit(.finish, now: after(18)))
        game.move(to: zone.center, now: after(19))
        XCTAssertFalse(game.isSteering)
        XCTAssertNil(game.fix)
        XCTAssertNil(game.submit(.rematch, now: after(20)))
        XCTAssertEqual(game.fix?.point, zone.center)
        XCTAssertNil(game.catchRadius)
    }

    func testSteppedAndTappedPositionsStayInsideADateLinePark() throws {
        var game = Practice(name: "Bo", now: now)
        let zone = Zone.circle(center: Point(latitude: 10, longitude: 179.9999), radius: 100)
        XCTAssertNil(game.submit(.zone(zone), now: now))
        start(&game)
        game.move(to: zone.center, now: after(10))
        game.move(north: 0, east: 20, now: after(10))
        let east = try XCTUnwrap(game.fix?.point)
        XCTAssertLessThan(east.longitude, 0)
        XCTAssertEqual(east.distance(to: zone.center), 20, accuracy: 0.01)
        game.move(north: -2_000, east: 0, now: after(11))
        let south = try XCTUnwrap(game.fix?.point)
        XCTAssertTrue(zone.contains(south))
        XCTAssertEqual(south.distance(to: zone.center), zone.radius, accuracy: 1)
        game.move(to: Point(latitude: 11, longitude: 179.9999), now: after(12))
        let north = try XCTUnwrap(game.fix?.point)
        XCTAssertTrue(zone.contains(north))
        XCTAssertGreaterThan(north.latitude, zone.center.latitude)
        XCTAssertEqual(north.distance(to: zone.center), zone.radius, accuracy: 1)
    }

    func testSeekerCanFindBothMovingHidersWithOnlyRoundedClues() throws {
        var game = Practice(name: "Bo", now: now)
        let center = try XCTUnwrap(game.room.zone?.center)
        start(&game)
        game.move(to: center, now: after(10))
        let radius = try XCTUnwrap(game.catchRadius)
        XCTAssertEqual(radius, 20)
        let first = try XCTUnwrap(game.room.hidden.first)
        let initial = game.radar.ranges
        XCTAssertNotNil(game.submit(.catchPlayer(first.id), now: after(10)))
        XCTAssertEqual(game.room.hidden.count, 2)
        game.tick(now: after(20))
        XCTAssertNotEqual(game.radar.ranges, initial)
        XCTAssertEqual(game.radar.pingAt, after(20))

        // Sweep a ring, confirming only when the clue is close. No access to bot coordinates.
        for index in 0..<8 where game.room.active {
            let angle = Double(index) * .pi / 4
            let time = after(21 + index)
            game.move(to: center, now: time)
            game.move(north: 60 * cos(angle), east: 60 * sin(angle), now: time)
            XCTAssertEqual(game.radar.pingAt, after(index < 4 ? 20 : 25))
            XCTAssertTrue(game.radar.ranges.values.allSatisfy { $0 >= 10 && $0.isMultiple(of: 10) })
            for player in game.room.hidden {
                XCTAssertNil(game.radar.allies[player.id])
                let range = try XCTUnwrap(game.radar.ranges[player.id])
                if range <= radius {
                    XCTAssertNil(game.submit(.catchPlayer(player.id), now: time))
                    XCTAssertEqual(game.room.player(player.id)?.foundBy, "me")
                    XCTAssertNil(game.radar.ranges[player.id])
                }
            }
        }
        XCTAssertEqual(game.room.outcome, .caught)
        XCTAssertEqual(game.radar, Radar())
        XCTAssertFalse(game.isSteering)
    }

    func testHiderCanDodgeThePursuerOrBeCaughtByStandingStill() throws {
        var game = Practice(name: "Jo", now: now)
        let zone = try XCTUnwrap(game.room.zone)
        let north = zone.points[0]
        let south = zone.points[zone.points.count / 2]
        XCTAssertNil(game.submit(.team("me", .hider), now: now))
        for ally in game.room.hidden where ally.id != "me" {
            XCTAssertNil(game.submit(.remove(ally.id), now: now))
        }
        start(&game)
        game.move(to: north, now: after(1))
        XCTAssertTrue(game.isSteering)
        XCTAssertNil(game.catchRadius)
        XCTAssertEqual(game.fix?.point, north)
        XCTAssertTrue(game.radar.ranges.isEmpty)
        game.tick(now: after(10))
        let seeker = try XCTUnwrap(game.room.seekers.first)
        let initial = try XCTUnwrap(game.radar.ranges[seeker.id])
        game.tick(now: after(20))
        XCTAssertLessThan(try XCTUnwrap(game.radar.ranges[seeker.id]), initial)
        XCTAssertNil(game.radar.allies[seeker.id])

        var stationary = game
        stationary.tick(now: after(30))
        XCTAssertEqual(stationary.room.outcome, .caught)
        XCTAssertEqual(stationary.room.player("me")?.foundBy, seeker.id)
        XCTAssertNil(stationary.fix)

        // Let the pursuer cross the middle before going to the opposite side.
        for (seconds, spot) in [(20, south), (40, north), (60, south)] {
            game.move(to: spot, now: after(seconds))
            XCTAssertEqual(game.fix?.point, spot)
            XCTAssertGreaterThan(try XCTUnwrap(game.radar.ranges[seeker.id]), initial)
        }
        game.tick(now: after(70))
        XCTAssertEqual(game.room.outcome, .escaped)
        XCTAssertEqual(game.radar, Radar())
    }

    func testTakingOverMidChaseKeepsPriorCatchesAndFinishesThePursuit() throws {
        var game = Practice(name: "Bo", now: now)
        XCTAssertNil(game.submit(.team("me", .hider), now: now))
        start(&game)
        game.tick(now: after(32))
        let found = try XCTUnwrap(game.room.players.first { $0.foundAt != nil })
        XCTAssertEqual(game.room.hidden.count, 2)
        XCTAssertEqual(game.radar.allies.count, 1)

        game.move(to: try XCTUnwrap(game.room.zone?.center), now: after(32))
        for second in 33...69 where game.room.active {
            game.tick(now: after(second))
        }
        XCTAssertEqual(game.room.player(found.id)?.foundAt, found.foundAt)
        XCTAssertEqual(game.room.player("me")?.foundBy, game.room.seekers.first?.id)
        XCTAssertEqual(game.room.outcome, .caught)
        XCTAssertFalse(game.isSteering)
        XCTAssertEqual(game.radar, Radar())
    }
}
