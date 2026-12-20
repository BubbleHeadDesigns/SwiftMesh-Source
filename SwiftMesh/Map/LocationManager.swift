//
//  LocationManager.swift
//  SwiftMesh
//
//  Wraps CoreLocation for "Share own location" (Must). Location is only
//  pushed to the node when the user turns sharing on; this class never
//  sends anything over the mesh itself, it just tracks the phone's GPS.
//
//  A shared singleton rather than a per-view instance: MessagingCenter
//  (not a View, and alive regardless of which tab is open) needs the
//  phone's current location to pair with a received packet's SNR for the
//  signal heatmap, and every view that wants GPS should observe the same
//  CoreLocation session rather than each spinning up its own.
//

import Foundation
import CoreLocation
import Observation

/// Shared by the continuous and one-shot location callbacks. Keep each
/// coordinate, timestamp and accuracy together when callbacks arrive out of order.
struct LocationFixCache {
    private(set) var authorized: Bool
    private(set) var fix: CLLocation?
    private(set) var authorizationRevision = 0
    private var authorizedSince: Date?

    init(authorized: Bool) {
        self.authorized = authorized
    }

    mutating func setAuthorized(_ allowed: Bool, now: Date = .now) {
        guard authorized != allowed else { return }
        authorized = allowed
        authorizationRevision &+= 1
        fix = nil
        authorizedSince = allowed ? now : nil
    }

    mutating func receive(_ locations: [CLLocation], now: Date = .now) {
        guard authorized else { return }
        for candidate in locations {
            guard CLLocationCoordinate2DIsValid(candidate.coordinate),
                  candidate.horizontalAccuracy.isFinite, candidate.horizontalAccuracy >= 0,
                  candidate.timestamp.timeIntervalSince(now).isFinite,
                  candidate.timestamp.timeIntervalSince(now) <= 5,
                  candidate.timestamp >= (authorizedSince ?? .distantPast) else { continue }
            if let fix, fix.timestamp <= now.addingTimeInterval(5) {
                if candidate.timestamp < fix.timestamp { continue }
                if candidate.timestamp == fix.timestamp && candidate.horizontalAccuracy >= fix.horizontalAccuracy {
                    continue
                }
            }
            fix = candidate
        }
    }
}

/// Distance sorting and route history share refresh work without
/// changing the movement filter or other continuous location users.
struct OriginRefreshDemand {
    private var reasons = Set<String>()

    mutating func start(_ reason: String) -> Bool {
        reasons.insert(reason).inserted && reasons.count == 1
    }

    mutating func stop(_ reason: String) -> Bool {
        reasons.remove(reason) != nil && reasons.isEmpty
    }

    static func needsRefresh(timestamp: Date?, accuracy: Double?, now: Date) -> Bool {
        guard let timestamp, let accuracy, (0...200).contains(accuracy) else { return true }
        return !(-5..<80).contains(now.timeIntervalSince(timestamp))
    }
}

@MainActor
@Observable
final class LocationManager: NSObject, CLLocationManagerDelegate {
    static let shared = LocationManager()

    private(set) var authorizationStatus: CLAuthorizationStatus
    private var cache: LocationFixCache
    var currentLocation: CLLocationCoordinate2D? { cache.fix?.coordinate }
    var authorizationRevision: Int { cache.authorizationRevision }
    private(set) var headingDegrees: CLLocationDirection?
    /// Accuracy radius (m) and time of the latest fix, for features that must
    /// reject imprecise or stale positions (wardriving).
    var currentHorizontalAccuracy: CLLocationAccuracy? { cache.fix?.horizontalAccuracy }
    var currentFixTimestamp: Date? { cache.fix?.timestamp }

    private let manager = CLLocationManager()
    // A one-shot request on the continuous manager is ignored while it
    // is already updating. Keep the shared movement filter and wardrive
    // mode intact, including when the operator is stationary.
    @ObservationIgnored private lazy var originRefresh: CLLocationManager = {
        let request = CLLocationManager()
        request.desiredAccuracy = kCLLocationAccuracyHundredMeters
        request.delegate = self
        return request
    }()

    var authorizedForOrigins: Bool {
        cache.authorized && Self.allowsLocation(manager.authorizationStatus)
    }

    private static func allowsLocation(_ authorizationStatus: CLAuthorizationStatus) -> Bool {
        #if os(iOS)
        authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse
        #else
        authorizationStatus == .authorizedAlways
        #endif
    }

    func refreshOrigin() {
        guard authorizedForOrigins else { return }
        originRefresh.requestLocation()
    }

    @ObservationIgnored private var refreshDemand = OriginRefreshDemand()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    func startOriginUpdates(reason: String) {
        startUpdating(reason: reason)
        guard refreshDemand.start(reason) else { return }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                if let self {
                    if OriginRefreshDemand.needsRefresh(timestamp: self.currentFixTimestamp,
                                                        accuracy: self.currentHorizontalAccuracy, now: .now) {
                        self.refreshOrigin()
                    }
                } else { return }
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    func stopOriginUpdates(reason: String) {
        stopUpdating(reason: reason)
        guard refreshDemand.stop(reason) else { return }
        refreshTask?.cancel()
        refreshTask = nil
        originRefresh.stopUpdatingLocation()
    }

    /// Several independent features now share this one instance (own-
    /// location display, sharing, local track recording, the signal
    /// heatmap, and DeviceTabView's companion-GPS auto-update) — each
    /// registers the name of the thing it's turning on, and updates only
    /// actually stop once every registered reason has been withdrawn.
    /// Without this, one view calling stopUpdating() (e.g. the user
    /// turning off companion GPS auto-update) would silently kill updates
    /// another feature still needs.
    private var activeReasons: Set<String> = []
    /// The subset that also needs the compass. Only Point the Way does; it
    /// used to start for every location use and report several times a
    /// second for as long as any of them ran.
    private var headingReasons: Set<String> = []

    override init() {
        let initial = manager.authorizationStatus
        authorizationStatus = initial
        cache = LocationFixCache(authorized: Self.allowsLocation(initial))
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = Self.everydayDistanceFilter
    }

    /// Movement smaller than this isn't reported, outside a wardrive
    /// session: nothing else here needs finer than the ~100 m accuracy it
    /// asks for, and each fix redraws whatever shows the position.
    private static let everydayDistanceFilter: CLLocationDistance = 10

    func requestAuthorization() {
        manager.requestWhenInUseAuthorization()
    }

    func startUpdating(reason: String, needsHeading: Bool = false) {
        activeReasons.insert(reason)
        if needsHeading { headingReasons.insert(reason) }
        manager.startUpdatingLocation()
        #if os(iOS)
        if !headingReasons.isEmpty, CLLocationManager.headingAvailable() {
            manager.startUpdatingHeading()
        }
        #endif
    }

    func stopUpdating(reason: String) {
        activeReasons.remove(reason)
        #if os(iOS)
        if headingReasons.remove(reason) != nil, headingReasons.isEmpty {
            manager.stopUpdatingHeading()
            headingDegrees = nil
        }
        #endif
        guard activeReasons.isEmpty else { return }
        manager.stopUpdatingLocation()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        bleLog("LocationManager: authorization -> \(status.rawValue)")
        Task { @MainActor in
            self.authorizationStatus = status
            let isAuthorized = Self.allowsLocation(status)
            self.cache.setAuthorized(isAuthorized)
            if !isAuthorized { self.headingDegrees = nil }
            if isAuthorized, !self.activeReasons.isEmpty {
                self.manager.startUpdatingLocation()
                #if os(iOS)
                if !self.headingReasons.isEmpty, CLLocationManager.headingAvailable() {
                    self.manager.startUpdatingHeading()
                }
                #endif
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            self.cache.receive(locations)
        }
    }

    /// Wardriving needs a precise fix and must keep updating with the
    /// screen off (the `location` background mode). Everything else in the
    /// app is fine with ~100 m and foreground-only, so this is switched on
    /// only for the length of a wardrive session.
    func setWardriveMode(_ enabled: Bool) {
        manager.desiredAccuracy = enabled ? kCLLocationAccuracyNearestTenMeters : kCLLocationAccuracyHundredMeters
        manager.distanceFilter = enabled ? kCLDistanceFilterNone : Self.everydayDistanceFilter
        #if os(iOS)
        manager.allowsBackgroundLocationUpdates = enabled
        manager.showsBackgroundLocationIndicator = enabled
        manager.pausesLocationUpdatesAutomatically = !enabled
        #endif
    }

    // No prior implementation of this at all — a CoreLocation failure
    // (no GPS fix available, denied permission, airplane mode, etc.) was
    // completely silent: no log, no error state, nothing. Confirmed live
    // the own-location map marker still didn't appear after four rounds
    // of fixes aimed at how the marker is framed/rendered once a
    // coordinate exists — this logs whether a coordinate is even being
    // obtained in the first place, which none of those fixes could help
    // with if it isn't.
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        bleLog("LocationManager: didFailWithError \(error)")
    }

    #if os(iOS)
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        Task { @MainActor in if self.authorizedForOrigins { self.headingDegrees = heading } }
    }
    #endif
}

/// The one place the phone's GPS fix is actually written to the connected
/// node. Both surfaces that offer this — the Device tab's "Update companion
/// from this device's GPS" and the Map tab's "Share My Location" — bind to
/// the same `companionGPSAutoUpdateEnabled` setting and route through here,
/// so when both tabs are alive at once (TabView keeps them resident) a
/// single GPS tick produces one write, not two, and the throttle is shared
/// rather than per-view.
@MainActor
enum CompanionGPSPusher {
    /// `@AppStorage` key shared by every toggle that means "keep the node's
    /// location in step with this phone".
    static let autoUpdateEnabledKey = "companionGPSAutoUpdateEnabled"

    /// Minimum spacing between automatic pushes. Each one is a full
    /// `setLocation` round trip over the companion link.
    static let minimumInterval: TimeInterval = 60

    private static var lastPushByProfile: [String: Date] = [:]

    /// Pushes `coordinate` to the node unless an automatic push for this
    /// profile happened within `minimumInterval`. Returns `nil` when throttled,
    /// otherwise whether the node accepted the write. `force` bypasses the
    /// throttle (user-initiated "Update Now").
    @discardableResult
    static func push(
        _ coordinate: CLLocationCoordinate2D,
        profileID: String,
        using nodeConfig: NodeConfigService,
        force: Bool = false
    ) async -> Bool? {
        if !force,
           let last = lastPushByProfile[profileID],
           Date.now.timeIntervalSince(last) < minimumInterval {
            return nil
        }
        lastPushByProfile[profileID] = .now
        return await nodeConfig.setLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}
