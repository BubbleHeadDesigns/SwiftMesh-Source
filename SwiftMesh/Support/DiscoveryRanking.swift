import CoreLocation
import Foundation
import MeshCore

enum DiscoveryRanking {
    /// Bound relevance to a few days so old nodes eventually yield to
    /// fresh adverts. A short or shared prefix is weak evidence of a relay.
    static func retained(_ entries: [HeardNodeDirectory.Entry], limit: Int,
                         routes: [ContactRoute], here: RouteOrigin?, now: Date) -> [HeardNodeDirectory.Entry] {
        let recent = routes.filter { $0.score(from: nil, now: now) != nil }
        let destinations = Set(recent.map { $0.contactKey.hexString.lowercased() })
        let prefixes = Set(recent.flatMap { $0.path.hops.map { $0.lowercased() } })
        // Only count relay-capable nodes in this directory. A shared prefix
        // cannot identify which candidate carried the successful packet.
        let widths = Set(prefixes.map(\.count)).sorted(by: >)
        var counts = [String: Int]()
        if widths.contains(where: { $0 > 2 }) {
            for entry in entries where RepeaterResolver.isRelay(entry.typeRawValue) {
                let key = entry.publicKeyHex.lowercased()
                for width in widths where width > 2 && key.count >= width {
                    let prefix = String(key.prefix(width))
                    if prefixes.contains(prefix) { counts[prefix, default: 0] += 1 }
                }
            }
        }
        let ranked = entries.map { entry -> (HeardNodeDirectory.Entry, Double) in
            let key = entry.publicKeyHex.lowercased()
            var days = min(0, entry.lastHeard.timeIntervalSince(now) / 86400)
            if destinations.contains(key) {
                days += 7
            } else if RepeaterResolver.isRelay(entry.typeRawValue) {
                for width in widths where key.count >= width {
                    let prefix = String(key.prefix(width))
                    guard prefixes.contains(prefix) else { continue }
                    days += width > 2 && counts[prefix] == 1 ? 5 : 1
                    break
                }
            }
            if let meters = distance(here, entry.latitude, entry.longitude) {
                days += 3 / (1 + meters / 10000)
            }
            return (entry, days)
        }
        return ranked.sorted {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            if $0.0.lastHeard != $1.0.lastHeard { return $0.0.lastHeard > $1.0.lastHeard }
            return $0.0.publicKeyHex < $1.0.publicKeyHex
        }.prefix(limit).map(\.0)
    }

    static func distance(_ here: RouteOrigin?, _ lat: Double?, _ lon: Double?) -> Double? {
        guard let here, let lat, let lon, lat != 0 || lon != 0 else { return nil }
        let point = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        guard CLLocationCoordinate2DIsValid(point) else { return nil }
        let meters = GeoMath.distanceMeters(here.coordinate, point)
        return meters.isFinite ? meters : nil
    }

    /// Count every candidate, including those without coordinates. A
    /// prefix shared with an unlocated node is still ambiguous.
    static func distances(_ nodes: [RepeaterResolver.Candidate], here: RouteOrigin) -> [String: Double] {
        var result = [String: Double]()
        var seen = Set<String>()
        for node in nodes where node.keyHex.count == 64 {
            let key = node.keyHex.lowercased()
            let prefix = String(key.prefix(16))
            let value = distance(here, node.latitude, node.longitude)
            result[key] = value
            result[prefix] = seen.insert(prefix).inserted ? value : nil
        }
        return result
    }
}
