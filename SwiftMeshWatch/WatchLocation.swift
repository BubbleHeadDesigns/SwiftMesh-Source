//
//  WatchLocation.swift
//  SwiftMeshWatch
//
//  The watch's own position and compass heading, for distances in the
//  node list, the compass, and "share my location". Updates run only while
//  a screen that needs them is showing (start/stop), to spare the battery.
//

import CoreLocation
import Observation

@MainActor
@Observable
final class WatchLocation: NSObject {
    private(set) var coordinate: CLLocationCoordinate2D?
    private var lastFix: CLLocation?
    var reportCoordinate: CLLocationCoordinate2D? {
        guard !isDenied, let fix = lastFix, CLLocationCoordinate2DIsValid(fix.coordinate),
              MECPReport.usableWatchFix(timestamp: fix.timestamp, accuracy: fix.horizontalAccuracy)
        else { return nil }
        return fix.coordinate
    }

    /// Degrees clockwise from true north (magnetic if true isn't available).
    private(set) var heading: Double?
    private(set) var isDenied = false

    private let manager = CLLocationManager()
    private var users = 0

    var headingAvailable: Bool { CLLocationManager.headingAvailable() }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    /// Counted, so two screens can each start and stop without cutting the
    /// other off.
    func start(heading wantsHeading: Bool = false) {
        users += 1
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .denied, .restricted: isDenied = true
        default: break
        }
        manager.startUpdatingLocation()
        if wantsHeading, headingAvailable { manager.startUpdatingHeading() }
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    /// One fix for sharing, waiting a few seconds for one if needed.
    func currentFix(timeout: Duration = .seconds(8)) async -> CLLocationCoordinate2D? {
        if let coordinate { return coordinate }
        start()
        defer { stop() }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if let coordinate { return coordinate }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return coordinate
    }
}

extension WatchLocation: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last, latest.horizontalAccuracy >= 0 else { return }
        let coordinate = latest.coordinate
        Task { @MainActor in
            self.coordinate = coordinate
            self.lastFix = latest
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        let value = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        Task { @MainActor in self.heading = value }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.isDenied = status == .denied || status == .restricted
            if self.isDenied { self.lastFix = nil }
            if status == .authorizedWhenInUse || status == .authorizedAlways, self.users > 0 {
                self.manager.startUpdatingLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
