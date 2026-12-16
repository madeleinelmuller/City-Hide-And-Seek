import Foundation

private let earthRadius = 6_371_008.8
private let radians = Double.pi / 180

struct Point: Codable, Hashable, Sendable {
    let latitude: Double
    let longitude: Double

    var isValid: Bool {
        (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    /// Great-circle distance in meters. A malformed point can never count as nearby.
    func distance(to other: Point) -> Double {
        guard isValid, other.isValid else { return .infinity }
        // Longitudes converge at each pole, and ±180° denote the same meridian.
        if abs(latitude) == 90 || abs(other.latitude) == 90 {
            return earthRadius * abs(other.latitude - latitude) * radians
        }
        let lat = sin((other.latitude - latitude) * radians / 2)
        let delta = (other.longitude - longitude).remainder(dividingBy: 360)
        let lon = sin(delta * radians / 2)
        let h = lat * lat + cos(latitude * radians) * cos(other.latitude * radians) * lon * lon
        return 2 * earthRadius * asin(sqrt(min(1, h)))
    }
}

struct Zone: Codable, Hashable, Sendable {
    static let maximumPointCount = 64
    let points: [Point]
    let center: Point
    let radius: Double
    let isCircle: Bool
    let validationError: String?
    private let vertices: [Vertex]

    // Peers send only the outline. Recompute all derived values, including validity.
    private enum CodingKeys: CodingKey { case points }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        self.init(points: try data.decode([Point].self, forKey: .points))
    }

    init(points: [Point]) {
        self.points = points
        guard points.count <= Self.maximumPointCount, points.allSatisfy(\.isValid) else {
            center = Point(latitude: 0, longitude: 0)
            radius = 0
            isCircle = false
            vertices = []
            validationError = "Use at most \(Self.maximumPointCount) valid points."
            return
        }
        let origin = Self.midpoint(of: points)
        center = origin
        radius = points.map { origin.distance(to: $0) }.max() ?? 0
        vertices = points.map { Vertex($0, origin: origin) }
        validationError = Self.validate(vertices, radius: radius)
        isCircle = validationError == nil && Self.isRegularRing(vertices, radius: radius)
    }

    static func circle(center: Point, radius: Double) -> Zone {
        guard center.isValid, (100...2_000).contains(radius) else { return Zone(points: []) }
        let lat = center.latitude * radians
        let angle = radius / earthRadius
        // Rotate a ring of unit vectors into the local east/north frame. This also
        // works when a ring straddles the date line or contains a pole.
        let points = (0..<maximumPointCount).map { index in
            let bearing = 2 * Double.pi * Double(index) / Double(maximumPointCount)
            let east = sin(angle) * sin(bearing)
            let north = sin(angle) * cos(bearing)
            let x = cos(angle) * cos(lat) - north * sin(lat)
            let z = cos(angle) * sin(lat) + north * cos(lat)
            let lon = center.longitude + atan2(east, x) / radians
            return Point(
                latitude: atan2(z, hypot(x, east)) / radians,
                longitude: lon > 180 ? lon - 360 : (lon < -180 ? lon + 360 : lon)
            )
        }
        return Zone(points: points)
    }

    func contains(_ point: Point) -> Bool {
        guard validationError == nil, center.distance(to: point) <= radius + 0.5 else { return false }
        // Straight edges between sampled points cut up to 2.4 m off a 2 km circle.
        if isCircle { return true }
        let p = Vertex(point, origin: center)
        var inside = false
        var a = vertices[vertices.count - 1]
        for b in vertices {
            // A fix on a corner or within half a meter of an edge is in bounds.
            if p.squaredDistance(from: a, to: b) <= 0.25 { return true }
            if (a.y > p.y) != (b.y > p.y) {
                let crossing = a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y)
                if p.x < crossing { inside.toggle() }
            }
            a = b
        }
        return inside
    }

    /// Recognize a circle from its validated outline, including after decoding.
    /// Check both the radius and the spacing so custom drawings retain their edges.
    private static func isRegularRing(_ vertices: [Vertex], radius: Double) -> Bool {
        guard vertices.count == maximumPointCount, radius >= 100 - 0.001 else { return false }
        let edge = 2 * radius * sin(.pi / Double(maximumPointCount))
        var previous = vertices[vertices.count - 1]
        for point in vertices {
            guard abs(hypot(point.x, point.y) - radius) <= 0.001,
                abs(hypot(point.x - previous.x, point.y - previous.y) - edge) <= 0.001
            else { return false }
            previous = point
        }
        return true
    }

    private static func midpoint(of points: [Point]) -> Point {
        // Average on the unit sphere so ±180° stays near the center of a local zone.
        var x = 0.0
        var y = 0.0
        var z = 0.0
        for point in points {
            let lat = point.latitude * radians
            let lon = point.longitude * radians
            x += cos(lat) * cos(lon)
            y += cos(lat) * sin(lon)
            z += sin(lat)
        }
        return Point(latitude: atan2(z, hypot(x, y)) / radians, longitude: atan2(y, x) / radians)
    }

    private static func validate(_ v: [Vertex], radius: Double) -> String? {
        guard v.count >= 3 else { return "Tap at least three points to draw a zone." }
        // Allow for floating-point error when projecting a ring at either limit.
        guard radius >= 40 - 0.001, radius <= 2_000 + 0.001 else {
            return "Keep the zone radius between 40 m and 2 km."
        }
        for i in v.indices {
            let next = (i + 1) % v.count
            let a = v[i]
            let b = v[next]
            for j in v.indices where j != i && j != next {
                let c = v[j]
                // This also catches repeated vertices, touching and retraced edges.
                if c.squaredDistance(from: a, to: b) < 0.01 {
                    return "Space points apart and avoid overlapping lines."
                }
                let end = (j + 1) % v.count
                guard j > i, end != i else { continue }
                let d = v[end]
                if a.side(of: c, d) * b.side(of: c, d) < 0,
                    c.side(of: a, b) * d.side(of: a, b) < 0
                {
                    return "Draw the zone without crossing its edges."
                }
            }
        }
        return nil
    }
}

/// Orthographic projection onto the local tangent plane, in meters. At the
/// 2 km limit the radial projection error is less than a millimeter.
private struct Vertex: Hashable, Sendable {
    let x: Double
    let y: Double

    init(_ point: Point, origin: Point) {
        let lat = point.latitude * radians
        let base = origin.latitude * radians
        let lon = (point.longitude - origin.longitude) * radians
        x = earthRadius * cos(lat) * sin(lon)
        y = earthRadius * (sin(lat) * cos(base) - cos(lat) * sin(base) * cos(lon))
    }

    func side(of a: Vertex, _ b: Vertex) -> Double {
        (b.x - a.x) * (y - a.y) - (b.y - a.y) * (x - a.x)
    }

    func squaredDistance(from a: Vertex, to b: Vertex) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        let along = (x - a.x) * dx + (y - a.y) * dy
        let t = lengthSquared > 0 ? max(0, min(1, along / lengthSquared)) : 0
        let rx = x - a.x - t * dx
        let ry = y - a.y - t * dy
        return rx * rx + ry * ry
    }
}
