import CoreLocation
import Observation

/// While "Use my location" is on, keeps `preferences.locatedPlace` on the Mac's current town.
/// Kilometre accuracy, and only moves of 3 km or more are reported, so it stays cheap.
@Observable final class WeatherLocator: NSObject, CLLocationManagerDelegate {
    private(set) var status: CLAuthorizationStatus = .notDetermined

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var updating = false

    init(preferences: Preferences) {
        self.preferences = preferences
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.distanceFilter = 3000
        status = manager.authorizationStatus
    }

    var isDenied: Bool { status == .denied || status == .restricted }
    private var isAuthorized: Bool { status == .authorizedAlways }   // macOS has no "when in use" state

    private var wanted: Bool { preferences.isEnabled(.liveInfo) && preferences.weatherUsesLocation }

    func start() { track() }

    /// Shows macOS's location prompt once. Called when the user opens the weather tab or turns the option on,
    /// never at launch.
    func requestAccess() {
        if wanted, status == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    private func track() {
        let want = withObservationTracking { wanted } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        apply(want)
    }

    private func apply(_ want: Bool) {
        let run = want && isAuthorized
        guard run != updating else { return }
        updating = run
        if run { manager.startUpdatingLocation() } else { manager.stopUpdatingLocation() }
    }

    // CLLocationManager calls back on the thread it was created on: the main thread.
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            status = self.manager.authorizationStatus
            apply(wanted)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let coordinate = location.coordinate
        MainActor.assumeIsolated { place(at: coordinate) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {}

    private func place(at coordinate: CLLocationCoordinate2D) {
        // Two decimals (about 1 km) is all the forecast needs, and all that leaves the Mac.
        let lat = (coordinate.latitude * 100).rounded() / 100, lon = (coordinate.longitude * 100).rounded() / 100
        Task {
            let placemark = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: lat, longitude: lon)).first
            let name = placemark?.locality ?? placemark?.subAdministrativeArea ?? placemark?.name
            guard wanted else { return }   // turned off while geocoding
            let place = Self.located(name: name, latitude: lat, longitude: lon, last: preferences.locatedPlace)
            if preferences.locatedPlace != place { preferences.locatedPlace = place }
        }
    }

    /// Without a name (offline, or the geocoder is rate limiting) a nearby last place lends its own.
    static func located(name: String?, latitude: Double, longitude: Double, last: WeatherPlace?) -> WeatherPlace {
        var place = WeatherPlace(name: name ?? "Current location", latitude: latitude, longitude: longitude)
        if name == nil, let last, last.isNear(place) { place.name = last.name }
        return place
    }
}

extension WeatherPlace {
    /// Within 5 km: the same weather, whatever the place is called.
    func isNear(_ other: WeatherPlace) -> Bool {
        CLLocation(latitude: latitude, longitude: longitude)
            .distance(from: CLLocation(latitude: other.latitude, longitude: other.longitude)) <= 5000
    }
}
