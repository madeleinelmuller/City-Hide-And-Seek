import XCTest

@testable import SeekCore

final class GeometryTests: XCTestCase {
    private let origin = Point(latitude: 0, longitude: 0)

    /// Convenient offsets in meters at the equator.
    private func point(_ east: Double, _ north: Double) -> Point {
        Point(latitude: north / 111_195, longitude: east / 111_195)
    }

    func testGreatCircleDistance() {
        let west = Point(latitude: 60, longitude: 179.999)
        let east = Point(latitude: 60, longitude: -179.999)
        XCTAssertEqual(west.distance(to: east), 111.195, accuracy: 0.01)
        XCTAssertEqual(west.distance(to: east), east.distance(to: west))
        XCTAssertEqual(west.distance(to: west), 0)
        XCTAssertEqual(origin.distance(to: Point(latitude: 0, longitude: 180)), 20_015_114, accuracy: 1)
    }

    func testMalformedCoordinatesCannotBeNearby() {
        let zone = Zone.circle(center: origin, radius: 100)
        for invalid in [
            Point(latitude: 90.01, longitude: 0), Point(latitude: 0, longitude: -181),
            Point(latitude: .nan, longitude: 0), Point(latitude: 0, longitude: .infinity),
        ] {
            XCTAssertFalse(invalid.isValid)
            XCTAssertEqual(origin.distance(to: invalid), .infinity)
            XCTAssertFalse(zone.contains(invalid))
            XCTAssertNotNil(Zone.circle(center: invalid, radius: 300).validationError)
            XCTAssertNotNil(Zone(points: [origin, point(100, 30), invalid]).validationError)
        }
    }

    func testCirclesAtBothLimitsAndAcrossPolesAndDateLine() {
        for center in [
            origin, Point(latitude: 37.77, longitude: -122.42),
            Point(latitude: -72.4, longitude: 179.9999),
            Point(latitude: 89.9999, longitude: -179.9999),
            Point(latitude: -90, longitude: 0),
        ] {
            for radius in [100.0, 300, 2_000] {
                let zone = Zone.circle(center: center, radius: radius)
                XCTAssertNil(zone.validationError)
                XCTAssertTrue(zone.contains(center))
                XCTAssertEqual(zone.center.distance(to: center), 0, accuracy: 0.001)
                XCTAssertEqual(zone.radius, radius, accuracy: 0.001)
                XCTAssertTrue(zone.points.allSatisfy { $0.isValid && zone.contains($0) })
                for vertex in zone.points {
                    XCTAssertEqual(vertex.distance(to: center), radius, accuracy: 0.001)
                }
            }
        }
    }

    func testCircleRadiusMustBeAllowed() {
        for radius in [-1.0, 0, 99.9, 2_000.01, .nan, .infinity] {
            let zone = Zone.circle(center: origin, radius: radius)
            XCTAssertNotNil(zone.validationError)
            XCTAssertFalse(zone.contains(origin))
        }
        let zone = Zone.circle(center: origin, radius: 300)
        XCTAssertTrue(zone.contains(point(0, 299)))
        XCTAssertFalse(zone.contains(point(0, 301)))
        XCTAssertFalse(zone.contains(Point(latitude: 0, longitude: 180)))
    }

    func testConcaveZoneBothWindingsAndInclusiveEdges() {
        let points = [
            origin, point(200, 0), point(200, 75), point(75, 75), point(75, 200), point(0, 200),
        ]
        for zone in [Zone(points: points), Zone(points: points.reversed())] {
            XCTAssertNil(zone.validationError)
            XCTAssertTrue(zone.contains(point(150, 50)))
            XCTAssertFalse(zone.contains(point(150, 150)))
            XCTAssertTrue(zone.contains(point(75, 75)))
            XCTAssertTrue(zone.contains(point(75, 120)))
            XCTAssertTrue(zone.contains(point(75.25, 120)))
            XCTAssertFalse(zone.contains(point(76, 120)))
            XCTAssertFalse(zone.contains(point(-10, 100)))
        }
    }

    func testPolygonCrossingDateLine() {
        let zone = Zone(points: [
            Point(latitude: -0.001, longitude: 179.999),
            Point(latitude: -0.001, longitude: -179.999),
            Point(latitude: 0.001, longitude: -179.999),
            Point(latitude: 0.001, longitude: 179.999),
        ])
        XCTAssertNil(zone.validationError)
        XCTAssertTrue(zone.contains(Point(latitude: 0, longitude: 180)))
        XCTAssertTrue(zone.contains(Point(latitude: 0, longitude: -180)))
        XCTAssertFalse(zone.contains(Point(latitude: 0, longitude: 179.998)))
        XCTAssertFalse(zone.contains(origin))
    }

    func testMalformedOrUnplayablePolygons() {
        let a = origin
        let b = point(100, 0)
        let c = point(100, 100)
        let d = point(0, 100)
        let invalid: [[Point]] = [
            [], [a, b], [a, b, point(200, 0)],
            [a, b, c, a], [a, b, b, c], [a, b, c, b, d],
            [a, c, b, d], [a, b, c, point(50, 0), d],
            [a, b, point(50, 0), c, d], [a, point(2, 0), point(0, 2)],
            [a, b, point(0, 5_000)], Array(repeating: a, count: Zone.maximumPointCount + 1),
        ]
        for points in invalid {
            let zone = Zone(points: points)
            XCTAssertNotNil(zone.validationError)
            XCTAssertFalse(zone.contains(a))
        }
        XCTAssertNil(Zone(points: [a, b, c]).validationError)
    }

    func testDecodedGeometryRecomputesDerivedValues() throws {
        let zone = Zone.circle(center: point(0, 80), radius: 300)
        let data = try JSONEncoder().encode(zone)
        let decoded = try JSONDecoder().decode(Zone.self, from: data)
        XCTAssertEqual(decoded, zone)
        let forged = Data(#"{"points":[],"radius":300,"validationError":null}"#.utf8)
        XCTAssertNotNil(try JSONDecoder().decode(Zone.self, from: forged).validationError)
    }
}
