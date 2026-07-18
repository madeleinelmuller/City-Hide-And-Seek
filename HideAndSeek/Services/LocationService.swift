import Foundation
import CoreLocation
import Combine

final class LocationService: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = LocationService()

    private let locationManager = CLLocationManager()
    private var wantsBackgroundUpdates = false
    private var requestedBackgroundUpgrade = false

    @Published var currentLocation: CLLocation?
    @Published var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published var locationError: String?

    /// A game should never start or publish proximity data from a cached,
    /// invalid, or wildly inaccurate GPS sample. Core Location may initially
    /// replay an old fix while it acquires a new one, so keep the acceptance
    /// policy in one place.
    private let maximumAcceptedHorizontalAccuracy: CLLocationAccuracy = 100
    private let maximumAcceptedAge: TimeInterval = 20

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.distanceFilter = 5
        locationManager.activityType = .fitness
        // Background updates are enabled only after the player has granted
        // Always permission for an active game. Keeping this off by default
        // avoids an unnecessary background-location indicator in the lobby.
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.showsBackgroundLocationIndicator = false
        authorizationStatus = locationManager.authorizationStatus
    }

    func requestPermission() {
        switch locationManager.authorizationStatus {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            startUpdating()
        case .denied, .restricted:
            locationError = "Location access is off. Enable it in Settings to play."
        @unknown default:
            break
        }
    }

    func startUpdating() {
        guard locationManager.authorizationStatus == .authorizedWhenInUse ||
                locationManager.authorizationStatus == .authorizedAlways else { return }
        let canUseBackgroundLocation = locationManager.authorizationStatus == .authorizedAlways
        locationManager.allowsBackgroundLocationUpdates = canUseBackgroundLocation
        locationManager.showsBackgroundLocationIndicator = canUseBackgroundLocation
        locationManager.startUpdatingLocation()
    }

    func stopUpdating() {
        wantsBackgroundUpdates = false
        locationManager.stopUpdatingLocation()
        locationManager.allowsBackgroundLocationUpdates = false
        locationManager.showsBackgroundLocationIndicator = false
        currentLocation = nil
        locationError = nil
    }

    /// Request background access only when a game has actually begun. The
    /// first request is always the smaller when-in-use permission; iOS may
    /// then present the Always upgrade when it is relevant to the player.
    func beginGameplayUpdates() {
        wantsBackgroundUpdates = true
        requestPermission()
        requestBackgroundUpgradeIfNeeded()
        startUpdating()
    }

    private func requestBackgroundUpgradeIfNeeded() {
        guard wantsBackgroundUpdates,
              !requestedBackgroundUpgrade,
              locationManager.authorizationStatus == .authorizedWhenInUse else { return }
        requestedBackgroundUpgrade = true
        locationManager.requestAlwaysAuthorization()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last(where: { candidate in
            candidate.horizontalAccuracy >= 0 &&
                candidate.horizontalAccuracy <= maximumAcceptedHorizontalAccuracy &&
                abs(candidate.timestamp.timeIntervalSinceNow) <= maximumAcceptedAge &&
                CLLocationCoordinate2DIsValid(candidate.coordinate)
        }) else {
            DispatchQueue.main.async {
                self.locationError = "Waiting for an accurate GPS location. Move outdoors or away from obstructions."
            }
            return
        }
        DispatchQueue.main.async {
            self.currentLocation = location
            self.locationError = nil
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async {
            self.authorizationStatus = manager.authorizationStatus
            if manager.authorizationStatus == .authorizedWhenInUse ||
               manager.authorizationStatus == .authorizedAlways {
                self.locationError = nil
                self.requestBackgroundUpgradeIfNeeded()
                self.startUpdating()
            } else if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
                self.locationError = "Location access is off. Enable it in Settings to play."
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        DispatchQueue.main.async {
            self.locationError = error.localizedDescription
        }
    }

    // MARK: - Distance Calculation

    static func distance(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> Double {
        let fromLoc = CLLocation(latitude: from.latitude, longitude: from.longitude)
        let toLoc = CLLocation(latitude: to.latitude, longitude: to.longitude)
        return fromLoc.distance(from: toLoc)
    }
}
