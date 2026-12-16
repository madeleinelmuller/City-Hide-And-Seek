import XCTest

@testable import SeekCore

final class BoundaryTests: XCTestCase {
    private let metersPerDegree = 6_371_008.8 * Double.pi / 180

    /// East and north in meters, near the intersection of the equator and the date line.
    private func point(_ east: Double, _ north: Double) -> Point {
        Point(latitude: north / metersPerDegree, longitude: (east > 0 ? -180 : 180) + east / metersPerDegree)
    }

    func testFullRadiusBetweenCircleCornersSurvivesSharing() throws {
        let center = point(0, 0)
        let circle = Zone.circle(center: center, radius: 2_000)
        let data = try JSONEncoder().encode(circle)
        let shared = try JSONDecoder().decode(Zone.self, from: data)

        // Halfway between two bearings the straight edge cuts 2.4 m off the radius.
        let angle = Double.pi / Double(Zone.maximumPointCount)
        func nearEdge(_ distance: Double) -> Point {
            point(distance * sin(angle), distance * cos(angle))
        }
        for zone in [circle, shared] {
            XCTAssertTrue(zone.isCircle)
            XCTAssertTrue(zone.contains(nearEdge(1_999)))
            XCTAssertTrue(zone.contains(nearEdge(2_000.4)))
            XCTAssertFalse(zone.contains(nearEdge(2_000.6)))
        }
    }

    func testEveryEditorRadiusRecognizedAtDateLineAndPoles() {
        for center in [
            point(0, 0), Point(latitude: 89.999, longitude: -179.999),
            Point(latitude: -90, longitude: 45), Point(latitude: 40.7812, longitude: -73.9665),
        ] {
            for radius in stride(from: 100.0, through: 2_000, by: 50) {
                let zone = Zone.circle(center: center, radius: radius)
                XCTAssertTrue(zone.isCircle, "Center \(center), radius \(radius)")
            }
        }
    }

    func testUnevenlySpacedOrCrossedOutlinesAreNotCircles() {
        var points = Zone.circle(center: point(0, 0), radius: 2_000).points
        // Moving two opposite corners along the ring preserves the center and all radii.
        let angle = Double.pi / Double(Zone.maximumPointCount)
        let x = 2_000 * sin(angle)
        let y = 2_000 * cos(angle)
        points[0] = point(x, y)
        points[points.count / 2] = point(-x, -y)
        let polygon = Zone(points: points)
        XCTAssertNil(polygon.validationError)
        XCTAssertFalse(polygon.isCircle)
        XCTAssertFalse(polygon.contains(point(-x, y)))

        points.swapAt(1, 2)
        let crossed = Zone(points: points)
        XCTAssertNotNil(crossed.validationError)
        XCTAssertFalse(crossed.isCircle)
        XCTAssertFalse(crossed.contains(crossed.center))
    }

    func testConcaveOutlineWithCenterOutsideAcrossDateLine() {
        let outline = [
            point(-150, -150), point(150, -150), point(150, 150), point(75, 150),
            point(75, -75), point(-75, -75), point(-75, 150), point(-150, 150),
        ]
        for corners in [outline, outline.reversed()] {
            let zone = Zone(points: corners)
            XCTAssertNil(zone.validationError)
            XCTAssertFalse(zone.contains(zone.center))
            XCTAssertTrue(zone.contains(point(-120, 20)))
            XCTAssertTrue(zone.contains(point(120, 20)))
            XCTAssertTrue(zone.contains(point(0, -120)))
            XCTAssertFalse(zone.contains(point(0, 20)))
            XCTAssertTrue(zone.contains(point(-74.6, 0)))
            XCTAssertFalse(zone.contains(point(-74.4, 0)))
        }
    }

    func testEquivalentLongitudesHaveZeroDistance() {
        for latitude in [-90.0, 90] {
            let pole = Point(latitude: latitude, longitude: 15)
            XCTAssertEqual(pole.distance(to: Point(latitude: latitude, longitude: -69)), 0)
        }
        let east = Point(latitude: 0, longitude: 180)
        let west = Point(latitude: 0, longitude: -180)
        XCTAssertEqual(east.distance(to: west), 0)
        let zone = Zone(points: [east, point(100, 0), point(100, 100), west, point(-100, 100)])
        XCTAssertNotNil(zone.validationError)
        XCTAssertFalse(zone.contains(east))
    }

    func testCluesRoundAcrossTheDateLineAtTheCatchThreshold() throws {
        let now = Date(timeIntervalSinceReferenceDate: 803_000_000)
        var room = Room(code: "ABC234", owner: "host", name: "Host", canChat: true)
        XCTAssertNil(room.admit("near", name: "Near", canChat: true))
        XCTAssertNil(room.admit("far", name: "Far", canChat: true))
        room.zone = .circle(center: point(0, 0), radius: 100)
        for player in room.players {
            XCTAssertNil(room.apply(.ready(true), from: player.id, at: now))
        }
        XCTAssertNil(room.apply(.start, from: "host", at: now))
        let search = try XCTUnwrap(room.searchAt)
        let seeker = try XCTUnwrap(room.player("host"))
        func fix(_ east: Double) -> Fix {
            Fix(point: point(east, 0), accuracy: 3, time: search)
        }
        let fixes = ["host": fix(-10), "near": fix(14.99), "far": fix(15.01)]
        var radar = Radar()
        radar.refresh(for: seeker, room: room, fixes: fixes, at: search)
        XCTAssertEqual(radar.ranges, ["near": 20, "far": 30])
    }
}
