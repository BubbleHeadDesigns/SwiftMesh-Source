import CoreLocation
import Foundation
import MeshCore

/// A cached outbound setting, not an observed inbound packet path.
struct OutboundPath: Codable, Hashable {
    let length: UInt8
    let bytes: Data

    init?(length: UInt8, bytes: Data) {
        guard let decoded = decodePathLen(length),
              decoded.byteLength <= PathEncoding.maxPathBytes,
              decoded.byteLength == bytes.count else { return nil }
        self.length = length
        self.bytes = bytes
    }

    var hops: [String] {
        guard let decoded = decodePathLen(length), decoded.byteLength == bytes.count else { return [] }
        let raw = Array(bytes)
        return stride(from: 0, to: raw.count, by: decoded.hashSize).map {
            Data(raw[$0..<($0 + decoded.hashSize)]).hexString
        }
    }

    var isValid: Bool { Self(length: length, bytes: bytes) != nil }
}

struct RouteNetwork: Codable, Hashable {
    let radioKey: Data
    let frequencyMHz: Double
    let bandwidthKHz: Double
    let sf: UInt8
    let cr: UInt8

    init(_ info: SelfInfo) {
        radioKey = info.publicKey
        frequencyMHz = info.radioFrequency
        bandwidthKHz = info.radioBandwidth
        sf = info.radioSpreadingFactor
        cr = info.radioCodingRate
    }
}

struct RouteOrigin: Codable, Equatable {
    static let maximumAge: TimeInterval = 120
    let latitude: Double
    let longitude: Double
    let accuracy: Double
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var isValid: Bool { CLLocationCoordinate2DIsValid(coordinate) && (0...200).contains(accuracy) }

    init?(_ point: CLLocationCoordinate2D, accuracy: Double, timestamp: Date, now: Date = .now) {
        latitude = point.latitude
        longitude = point.longitude
        self.accuracy = accuracy
        guard isValid, (-5...Self.maximumAge).contains(now.timeIntervalSince(timestamp)) else { return nil }
    }

    @MainActor static func current() -> Self? {
        let gps = LocationManager.shared
        guard gps.authorizedForOrigins else { return nil }
        guard let point = gps.currentLocation, let accuracy = gps.currentHorizontalAccuracy,
              let date = gps.currentFixTimestamp else { return nil }
        return Self(point, accuracy: accuracy, timestamp: date)
    }
}

struct ContactRoute: Codable, Identifiable {
    let id: UUID
    let profile: String
    let contactKey: Data
    let network: RouteNetwork
    let path: OutboundPath
    var origin: RouteOrigin?
    var successes: Int
    var failures: Int
    var lastSuccess: Date
    var lastAttempt: Date

    var isValid: Bool {
        !profile.isEmpty && contactKey.count == 32 && network.radioKey.count == 32 &&
        path.isValid && origin?.isValid != false && (1...1_000_000).contains(successes) &&
        (0...1_000_000).contains(failures) && lastSuccess <= lastAttempt
    }

    func distance(from here: RouteOrigin?) -> Double? {
        guard let here, let origin else { return nil }
        let meters = GeoMath.distanceMeters(here.coordinate, origin.coordinate)
        return meters.isFinite ? meters : nil
    }

    private var validThrough: Date { lastSuccess.addingTimeInterval(90 * 86_400) }

    /// The exact 90-day boundary is inclusive. Refresh one second later
    /// so a display tick cannot land on the last eligible instant.
    static func eligibilityChanges(for rows: [Self]) -> [Date] {
        Set(rows.flatMap { [$0.lastSuccess, $0.validThrough.addingTimeInterval(1)] }).sorted()
    }

    func canRestore(on currentNetwork: RouteNetwork?, now: Date) -> Bool {
        currentNetwork == network && score(from: nil, now: now) != nil
    }

    func score(from here: RouteOrigin?, now: Date) -> Double? {
        factors(from: here, now: now)?.total
    }

    /// Keep the explanation and ranking on the same weighted values.
    func factors(from here: RouteOrigin?, now: Date) -> RouteScore? {
        let age = now.timeIntervalSince(lastSuccess) / 86400
        guard isValid, now >= lastSuccess, now <= validThrough else { return nil }
        let reliability = Double(successes + 1) / Double(successes + failures + 2)
        let freshness = pow(0.5, age / 14)
        let proximity = distance(from: here).map { 1 / (1 + $0 / 1000) } ?? 0
        return RouteScore(reliability: 0.45 * reliability, proximity: 0.30 * proximity,
                          freshness: 0.20 * freshness, hops: 0.05 / Double(1 + path.hops.count))
    }
}

struct RouteScore {
    let reliability: Double
    let proximity: Double
    let freshness: Double
    let hops: Double
    var total: Double { reliability + proximity + freshness + hops }
}

struct RouteRecommendation {
    enum Reason: Equatable {
        case onlyPath, tied, reliability, proximity, availableOrigin, freshness, fewerHops
    }

    let route: ContactRoute
    let alternative: ContactRoute?
    let reason: Reason
    var limitedEvidence: Bool { route.successes < 3 }

    init?(eligible: [ContactRoute], here: RouteOrigin?, now: Date) {
        let ranked = eligible.compactMap { row in
            row.factors(from: here, now: now).map { (route: row, score: $0) }
        }
        guard let winner = ranked.max(by: { $0.score.total < $1.score.total }) else { return nil }
        route = winner.route
        // Another origin for the same outbound setting is not an alternative path.
        guard let next = ranked.filter({ $0.route.path != winner.route.path })
            .max(by: { $0.score.total < $1.score.total }) else {
            alternative = nil
            reason = .onlyPath
            return
        }
        alternative = next.route
        guard winner.score.total != next.score.total else {
            reason = .tied
            return
        }
        let advantages: [(Reason, Double)] = [
            (.reliability, winner.score.reliability - next.score.reliability),
            (next.score.proximity == 0 ? .availableOrigin : .proximity,
             winner.score.proximity - next.score.proximity),
            (.freshness, winner.score.freshness - next.score.freshness),
            (.fewerHops, winner.score.hops - next.score.hops)
        ]
        reason = advantages.max(by: { $0.1 < $1.1 })?.0 ?? .tied
    }
}
