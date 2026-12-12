import CoreLocation
import Foundation
import Observation
import UIKit

extension Point {
    init(_ coordinate: CLLocationCoordinate2D) {
        self.init(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

extension Fix {
    fileprivate init(_ sample: CLLocation) {
        self.init(point: Point(sample.coordinate), accuracy: sample.horizontalAccuracy, time: sample.timestamp)
    }
}

@MainActor
@Observable
final class Positioning: NSObject {
    private(set) var point: Point?
    private(set) var accuracy: Double?
    private(set) var updatedAt: Date?
    private(set) var problem: String?
    private(set) var denied = false
    private(set) var alwaysAllowed = false
    @ObservationIgnored var onFix: ((Point, Double, Date) -> Void)?

    private let manager = CLLocationManager()
    @ObservationIgnored private var requested = false
    @ObservationIgnored private var backgroundRequested = false
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    override init() {
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyBest
        // Stationary hiders also need fresh samples.
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
        manager.delegate = self
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(applicationChanged(_:)), name: name, object: nil
            )
        }
        refresh()
    }

    func start(background: Bool) {
        let firstRequest = !requested
        requested = true
        backgroundRequested = background
        refresh()
        if firstRequest, manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    /// Only the player's explicit background-play action requests this upgrade.
    func requestAlways() {
        guard requested, manager.authorizationStatus == .authorizedWhenInUse else { return }
        manager.requestAlwaysAuthorization()
    }

    func stop() {
        requested = false
        backgroundRequested = false
        suspend()
        problem = nil
    }

    @objc private func applicationChanged(_ notification: Notification) {
        refresh()
    }

    private func refresh() {
        let status = manager.authorizationStatus
        alwaysAllowed = status == .authorizedAlways
        let authorized = alwaysAllowed || status == .authorizedWhenInUse
        let approximateOnly = authorized && manager.accuracyAuthorization == .reducedAccuracy
        denied = status == .denied || status == .restricted || approximateOnly
        // Core Location reports authorization at initialization and after Settings
        // changes. Neither event may start a new session by itself.
        guard requested else { return }
        guard authorized, !approximateOnly else {
            suspend()
            if approximateOnly {
                problem = "Turn on Precise Location in Settings to play."
            } else if denied {
                problem = "Allow location access in Settings to play."
            } else {
                problem = nil
            }
            return
        }

        let background = backgroundRequested && alwaysAllowed
        guard background || UIApplication.shared.applicationState != .background else {
            suspend()
            return
        }
        manager.allowsBackgroundLocationUpdates = background
        manager.showsBackgroundLocationIndicator = background
        guard startedAt == nil else { return }
        problem = nil
        startedAt = Date()
        manager.startUpdatingLocation()
    }

    private func suspend() {
        if startedAt != nil { manager.stopUpdatingLocation() }
        startedAt = nil
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
        clearFix()
    }

    private func clearFix() {
        expiry?.cancel()
        expiry = nil
        point = nil
        accuracy = nil
        updatedAt = nil
    }
}

// The manager is created on the main thread, whose run loop delivers its callbacks.
extension Positioning: @preconcurrency CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        refresh()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let startedAt else { return }
        // Drop a queued callback if it raced a lifecycle or permission change.
        let always = manager.authorizationStatus == .authorizedAlways
        guard always || manager.authorizationStatus == .authorizedWhenInUse,
            manager.accuracyAuthorization == .fullAccuracy,
            UIApplication.shared.applicationState != .background || (backgroundRequested && always)
        else {
            refresh()
            return
        }

        let now = Date()
        // A new session can begin with a cached sample from a previous game.
        guard
            let fix = locations.lazy.map(Fix.init).last(where: {
                $0.time >= startedAt && $0.time > (updatedAt ?? .distantPast)
                    && $0.time <= now && $0.usable(at: now)
            })
        else {
            if point == nil { problem = "Waiting for an accurate GPS fix. Try moving outdoors." }
            return
        }
        let timestamp = fix.time
        point = fix.point
        accuracy = fix.accuracy
        updatedAt = timestamp
        problem = nil
        expiry?.cancel()
        expiry = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(0, 20 + timestamp.timeIntervalSinceNow)))
            } catch { return }
            guard let self, self.updatedAt == timestamp else { return }
            self.clearFix()
            self.problem = "Waiting for a fresh GPS fix."
        }
        onFix?(fix.point, fix.accuracy, timestamp)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard startedAt != nil else { return }
        if (error as? CLError)?.code == .denied {
            suspend()
            denied = true
            alwaysAllowed = false
            problem = "Check Location Services and location access in Settings."
        } else if point == nil {
            problem = "Waiting for a GPS fix. Try moving outdoors."
        }
    }
}
