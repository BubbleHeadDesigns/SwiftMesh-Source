import Foundation
import MeshCore
import Observation

/// Local, bounded route observations. Separate from portable backups so
/// enabling location here never silently adds operator positions to exports.
@MainActor @Observable final class RouteHistory {
    static let shared = RouteHistory()
    private(set) var routes: [ContactRoute] = []
    private(set) var error: String?
    private(set) var loadFailed = false
    var hasUnsavedChanges: Bool { !loadFailed && error != nil }
    private var pendingRemoval = false
    private let file: URL?
    private let defaults: UserDefaults
    private var locationProfiles: Set<String>
    private static let preference = "routeOriginProfiles"
    private var active: Set<String> = []
    // An in-flight operation owns its token. The directory never retains
    // completed operations or keeps a permanent list of cleared contacts.
    @MainActor final class OperationToken {
        fileprivate let profile: String
        fileprivate let contact: Data
        fileprivate(set) var isValid = true

        fileprivate init(profile: String, contact: Data) {
            self.profile = profile
            self.contact = contact
        }
    }

    private let operations = NSHashTable<OperationToken>.weakObjects()

    func beginOperation(profile: String, contact: Data) -> OperationToken {
        let token = OperationToken(profile: profile, contact: contact)
        operations.add(token)
        return token
    }

    private func invalidate(profile: String, contact: Data? = nil) {
        for token in operations.allObjects where token.profile == profile &&
            (contact == nil || contact == token.contact) {
            token.isValid = false
        }
    }

    #if DEBUG
    init(simulatedProfile: String) {
        file = nil
        defaults = .standard
        locationProfiles = [simulatedProfile]
    }
    #endif

    init(file: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        .first?.appendingPathComponent("route-history-v1.json"), defaults: UserDefaults = .standard) {
        self.file = file
        self.defaults = defaults
        locationProfiles = Set(defaults.stringArray(forKey: Self.preference) ?? [])
        load()
    }

    func retryLoading() {
        guard loadFailed else { return }
        load()
    }

    private func load() {
        guard let file else { return }
        do {
            let loaded = try readRoutes(from: file)
            routes = loaded
        } catch CocoaError.fileReadNoSuchFile {
            // A new installation may not have a history file yet.
            routes = []
        } catch {
            loadFailed = true
            self.error = "Couldn’t read route history. Recording and clearing are paused to protect the saved file."
            return
        }
        loadFailed = false
        error = nil
    }

    private func readRoutes(from file: URL) throws -> [ContactRoute] {
        var result: [ContactRoute] = []
        let saved = try JSONDecoder().decode([ContactRoute].self, from: Data(contentsOf: file))
        var seen = Set<UUID>()
        var counts = [String: Int]()
        for row in saved where row.isValid && seen.insert(row.id).inserted {
            let key = row.profile + ":" + row.contactKey.hexString
            guard counts[key, default: 0] < 50 else { continue }
            counts[key, default: 0] += 1
            result.append(row)
            if result.count == 2000 { break }
        }
        return result
    }

    // Ephemeral, bounded diagnostics. No keys or coordinates in the log.
    private var notices: [(profile: String, key: Data, message: String, date: Date)] = []

    func note(_ message: String, profile: String, contact: Data) {
        notices.removeAll { $0.profile == profile && $0.key == contact }
        notices.insert((profile, contact, message, .now), at: 0)
        if notices.count > 50 { notices.removeLast() }
        bleLog("Route observation: " + message)
    }

    func latest(profile: String, contact: Data) -> String? {
        guard let notice = notices.first(where: { $0.profile == profile && $0.key == contact }) else { return nil }
        return notice.date.formatted(date: .omitted, time: .standard) + " · " + notice.message
    }

    func locationEnabled(_ profile: String) -> Bool { locationProfiles.contains(profile) }

    var retentionOrigin: RouteOrigin? {
        active.isDisjoint(with: locationProfiles) ? nil : RouteOrigin.current()
    }

    func setConnected(_ connected: Bool, profile: String) {
        if connected {
            active.insert(profile)
        } else {
            active.remove(profile)
            invalidate(profile: profile)
        }
        updateGPS(profile)
    }

    private var tracking = Set<String>()

    func refreshOrigin(for profile: String) {
        guard tracking.contains(profile) else { return }
        LocationManager.shared.refreshOrigin()
    }

    private func updateGPS(_ profile: String) {
        let reason = "routeHistory:" + profile
        if active.contains(profile) && locationEnabled(profile) {
            guard tracking.insert(profile).inserted else { return }
            LocationManager.shared.startOriginUpdates(reason: reason)
        } else {
            guard tracking.remove(profile) != nil else { return }
            LocationManager.shared.stopOriginUpdates(reason: reason)
        }
    }

    func setLocation(_ enabled: Bool, profile: String) {
        invalidate(profile: profile)
        if enabled {
            locationProfiles.insert(profile)
            LocationManager.shared.requestAuthorization()
        } else {
            locationProfiles.remove(profile)
        }
        defaults.set(Array(locationProfiles), forKey: Self.preference)
        updateGPS(profile)
    }

    func history(profile: String, contact: Data) -> [ContactRoute] {
        routes.filter { $0.profile == profile && $0.contactKey == contact }
    }

    func best(profile: String, contact: Data, network: RouteNetwork, here: RouteOrigin?, now: Date = .now) -> ContactRoute? {
        recommendation(profile: profile, contact: contact, network: network, here: here, now: now)?.route
    }

    func recommendation(profile: String, contact: Data, network: RouteNetwork,
                        here: RouteOrigin?, now: Date = .now) -> RouteRecommendation? {
        let eligible = history(profile: profile, contact: contact).filter { $0.network == network }
        return RouteRecommendation(eligible: eligible, here: here, now: now)
    }

    enum RecordResult: Equatable {
        case saved(timeouts: Int)
        case noPriorSuccess, originMismatch, invalid, saveFailed

        var timeoutMessage: String {
            switch self {
            case .saved(let count):
                "Direct request timed out. Saved timeouts for this route: \(count)."
            case .noPriorSuccess:
                "Timeout not counted. No previous success for this path on the current radio and network."
            case .originMismatch:
                "Timeout not counted. The send location didn’t match a saved origin for this path."
            case .invalid:
                "Invalid route details. History unchanged."
            case .saveFailed:
                "Direct request timed out. Saving route history failed."
            }
        }
    }

    @discardableResult
    func record(profile: String, contact: Data, network: RouteNetwork, path: OutboundPath,
                origin: RouteOrigin?, success: Bool, at date: Date = .now) -> RecordResult {
        guard path.isValid, contact.count == 32, network.radioKey.count == 32, !profile.isEmpty else { return .invalid }
        guard !loadFailed else { return .saveFailed }
        let point = locationEnabled(profile) ? origin : nil
        var updated = routes
        var hasPriorSuccess = false
        // A sample can fall within 400 m of two distinct saved origins.
        // Prefer the closest one, retaining history order for exact ties.
        var match: Int?
        var nearest = Double.infinity
        for (index, candidate) in updated.enumerated() {
            guard candidate.profile == profile, candidate.contactKey == contact,
                  candidate.network == network, candidate.path == path else { continue }
            hasPriorSuccess = true
            if candidate.origin == nil && point == nil {
                match = index
                break
            }
            guard let distance = candidate.distance(from: point),
                  distance <= 400, distance < nearest else { continue }
            match = index
            nearest = distance
            if distance == 0 { break }
        }
        var row: ContactRoute
        if let match {
            row = updated.remove(at: match)
            if success {
                row.successes = min(row.successes + 1, 1_000_000)
                row.lastSuccess = max(row.lastSuccess, date)
            } else {
                row.failures = min(row.failures + 1, 1_000_000)
            }
            row.lastAttempt = max(row.lastAttempt, date)
        } else {
            guard success else { return hasPriorSuccess ? .originMismatch : .noPriorSuccess }
            row = ContactRoute(id: UUID(), profile: profile, contactKey: contact, network: network,
                               path: path, origin: point, successes: 1, failures: 0,
                               lastSuccess: date, lastAttempt: date)
        }
        updated.insert(row, at: 0)
        var count = 0
        updated.removeAll {
            guard $0.profile == profile && $0.contactKey == contact else { return false }
            count += 1
            return count > 50
        }
        persist(Array(updated.prefix(2000)))
        return error == nil ? .saved(timeouts: row.failures) : .saveFailed
    }

    func clear(profile: String, contact: Data? = nil) {
        invalidate(profile: profile, contact: contact)
        notices.removeAll { $0.profile == profile && (contact == nil || $0.key == contact) }
        guard !loadFailed else { return }
        let remaining = routes.filter { $0.profile != profile || (contact != nil && $0.contactKey != contact) }
        if remaining.count < routes.count { pendingRemoval = true }
        persist(remaining)
    }

    func retrySaving() {
        guard hasUnsavedChanges else { return }
        persist(routes)
    }

    private func persist(_ updated: [ContactRoute]) {
        guard !loadFailed else { return }
        routes = updated
        guard let file else {
            pendingRemoval = false
            return
        }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: file, options: .atomic)
            pendingRemoval = false
            error = nil
        } catch {
            self.error = pendingRemoval
                ? "History was cleared in memory only. Saved routes and locations may return after reopening the app. Retry saving."
                : "Route history changes could not be saved. Retry before closing the app."
        }
    }
}
