//
//  RepeaterResolver.swift
//  SwiftMesh
//
//  Names the hops in a packet's path. Each hop is only a 1–3 byte prefix of
//  a repeater's public key; with one-byte prefixes and hundreds of nodes,
//  most prefixes match several. This used to take the first contact whose
//  key matched — often the wrong one, sometimes a companion radio that
//  doesn't even relay. Now:
//
//  - Candidates come from the companion's contacts AND every node this
//    phone has heard advertise (HeardNodeDirectory).
//  - Only repeaters and room servers count; companions and sensors don't
//    relay packets.
//  - When several still match, the path is walked back from the receiving
//    end: the last hop is the match nearest the receiving node, each earlier
//    hop the match nearest the hop after it. Without positions, the most
//    recently heard wins.
//  - A hop chosen from several is marked uncertain, shown as "Name?".
//

import Foundation
import MeshCore

enum RepeaterResolver {
    struct Candidate: Equatable {
        let keyHex: String
        let name: String
        let typeRawValue: UInt8
        let latitude: Double?
        let longitude: Double?
        let lastHeard: Date
        /// Known only from the MeshCore map (MeshCoreMapDirectory), not
        /// from a contact or an advert this device heard.
        var fromMap = false

        var hasPosition: Bool { latitude != nil && longitude != nil }
    }

    struct Hop: Equatable {
        let prefixHex: String
        /// Full key of the node chosen, if any matched.
        let keyHex: String?
        let name: String?
        /// False when the prefix matched several nodes and one was chosen.
        let isCertain: Bool

        /// "Name (ab12)", "Name? (ab12)" when chosen from several, or the
        /// bare prefix when nothing matched or the match has no name.
        var label: String {
            guard let name, !name.isEmpty else { return prefixHex }
            return isCertain ? "\(name) (\(prefixHex))" : "\(name)? (\(prefixHex))"
        }
    }

    /// Candidates bucketed by their first key byte, for fast prefix lookup.
    struct Index {
        fileprivate let buckets: [String: [Candidate]]

        init(_ candidates: [Candidate]) {
            buckets = Dictionary(grouping: candidates.filter { $0.keyHex.count >= 2 }) { String($0.keyHex.prefix(2)) }
        }

        /// Relaying nodes (repeaters, rooms) whose key starts with `prefixHex`.
        /// Nodes from the MeshCore map are only offered when no contact or
        /// heard node matches: those are known to be in range, the map's
        /// are only nearby on paper.
        func relays(matching prefixHex: String) -> [Candidate] {
            let prefix = prefixHex.lowercased()
            guard prefix.count >= 2 else { return [] }
            let all = (buckets[String(prefix.prefix(2))] ?? []).filter {
                RepeaterResolver.isRelay($0.typeRawValue) && $0.keyHex.hasPrefix(prefix)
            }
            let local = all.filter { !$0.fromMap }
            return local.isEmpty ? all : local
        }

        /// Any node with exactly this key.
        func node(keyHex: String) -> Candidate? {
            let key = keyHex.lowercased()
            guard key.count >= 2 else { return nil }
            return buckets[String(key.prefix(2))]?.first { $0.keyHex == key }
        }
    }

    static func isRelay(_ typeRawValue: UInt8) -> Bool {
        typeRawValue == ContactType.repeater.rawValue || typeRawValue == ContactType.room.rawValue
    }

    /// Merges contacts and heard adverts by key. The contact's name wins
    /// (the person may have it as they want it); a position or newer
    /// last-heard time from either side is kept.
    ///
    /// `map` (MeshCoreMapDirectory) gives a position to a known node that
    /// has none, and adds nodes known nowhere else, marked `fromMap`.
    static func candidates(
        contacts: [PersistedContact],
        heard: [HeardNodeDirectory.Entry],
        map: [MeshCoreMapDirectory.Entry] = []
    ) -> [Candidate] {
        var byKey: [String: Candidate] = [:]
        for entry in heard {
            let key = entry.publicKeyHex.lowercased()
            byKey[key] = Candidate(keyHex: key, name: entry.name, typeRawValue: entry.typeRawValue,
                                   latitude: entry.latitude, longitude: entry.longitude, lastHeard: entry.lastHeard)
        }
        for contact in contacts {
            let key = contact.publicKeyHex.lowercased()
            let existing = byKey[key]
            let hasLocation = contact.latitude != 0 || contact.longitude != 0
            byKey[key] = Candidate(
                keyHex: key,
                name: contact.advertisedName.isEmpty ? (existing?.name ?? "") : contact.advertisedName,
                typeRawValue: contact.typeRawValue,
                latitude: hasLocation ? contact.latitude : existing?.latitude,
                longitude: hasLocation ? contact.longitude : existing?.longitude,
                lastHeard: max(contact.lastAdvertisement, existing?.lastHeard ?? .distantPast)
            )
        }
        for entry in map {
            let key = entry.keyHex
            if let existing = byKey[key] {
                guard !existing.hasPosition else { continue }
                byKey[key] = Candidate(
                    keyHex: key, name: existing.name.isEmpty ? entry.name : existing.name,
                    typeRawValue: existing.typeRawValue,
                    latitude: entry.latitude, longitude: entry.longitude, lastHeard: existing.lastHeard
                )
            } else {
                byKey[key] = Candidate(
                    keyHex: key, name: entry.name, typeRawValue: entry.typeRawValue,
                    latitude: entry.latitude, longitude: entry.longitude,
                    lastHeard: entry.lastAdvert ?? .distantPast, fromMap: true
                )
            }
        }
        return Array(byKey.values)
    }

    /// - Parameters:
    ///   - prefixes: Hop prefixes in path order — first is nearest the
    ///     sender, last is the hop that handed the packet to the receiver.
    ///   - receiver: Where the receiving node is, if known.
    static func resolve(_ prefixes: [String], in index: Index, receiver: (latitude: Double, longitude: Double)?) -> [Hop] {
        var anchor = receiver
        var hops: [Hop] = []
        for prefix in prefixes.reversed() {
            let matches = index.relays(matching: prefix)
            let chosen: Candidate?
            switch matches.count {
            case 0: chosen = nil
            case 1: chosen = matches[0]
            default: chosen = best(of: matches, near: anchor)
            }
            if let chosen, let lat = chosen.latitude, let lon = chosen.longitude {
                anchor = (lat, lon)
            }
            // A match found only on the MeshCore map is never certain: a
            // repeater that isn't on the map could share the prefix.
            hops.append(Hop(prefixHex: prefix, keyHex: chosen?.keyHex, name: chosen?.name,
                            isCertain: matches.count == 1 && chosen?.fromMap != true))
        }
        return hops.reversed()
    }

    /// Nearest to `anchor` among those with a position, else the most
    /// recently heard.
    private static func best(of matches: [Candidate], near anchor: (latitude: Double, longitude: Double)?) -> Candidate? {
        if let anchor {
            let located = matches.compactMap { candidate -> (Candidate, Double)? in
                guard let lat = candidate.latitude, let lon = candidate.longitude else { return nil }
                return (candidate, squaredDistance(anchor, (lat, lon)))
            }
            if let nearest = located.min(by: { $0.1 < $1.1 }) { return nearest.0 }
        }
        return matches.max { $0.lastHeard < $1.lastHeard }
    }

    /// Good enough to compare which of two points is nearer; not a distance.
    private static func squaredDistance(_ a: (latitude: Double, longitude: Double), _ b: (latitude: Double, longitude: Double)) -> Double {
        let dLat = a.latitude - b.latitude
        let dLon = (a.longitude - b.longitude) * cos(a.latitude * .pi / 180)
        return dLat * dLat + dLon * dLon
    }
}

/// One resolver index per device, rebuilt only when the contacts or the
/// heard-node directory change — building it walks every contact and
/// every heard node, too much to repeat for each message bubble.
@MainActor
final class RepeaterIndexCache {
    static let shared = RepeaterIndexCache()

    private var cached: (signature: String, index: RepeaterResolver.Index)?
    /// Resolved hop labels per path, valid for the current index only.
    /// A chat resolves the same handful of paths for every bubble that
    /// scrolls into view; resolving each time was a measurable share of
    /// scroll hitches.
    private var labelMemo: [String: [String]] = [:]
    private var lastQuickKey = ""
    private var lastFullCheck = Date.distantPast
    private static let fullCheckInterval: TimeInterval = 5

    func index(for contacts: [PersistedContact]) -> RepeaterResolver.Index {
        let directory = HeardNodeDirectory.shared
        // Cheap part of the key first. Reading every contact's lastModified
        // touches each SwiftData object; done per call, that alone cost
        // ~740 ms of main thread in 8 s of chat scrolling. An edit that
        // keeps the count the same (a rename, a new position) is picked up
        // by the full check, at most a few seconds later.
        let mapDirectory = MeshCoreMapDirectory.shared
        let mapEntries = mapDirectory.activeEntries
        let quickKey = "\(contacts.first?.deviceProfileID ?? "")|\(contacts.count)|\(directory.revision)|\(mapDirectory.revision)|\(mapEntries.count)"
        if let cached, quickKey == lastQuickKey, Date.now.timeIntervalSince(lastFullCheck) < Self.fullCheckInterval {
            return cached.index
        }
        lastQuickKey = quickKey
        lastFullCheck = .now
        let newestContact = contacts.map(\.lastModified).max()?.timeIntervalSince1970 ?? 0
        let signature = "\(quickKey)|\(newestContact)"
        if let cached, cached.signature == signature { return cached.index }
        let index = RepeaterResolver.Index(
            RepeaterResolver.candidates(contacts: contacts, heard: Array(directory.entries.values), map: mapEntries)
        )
        cached = (signature, index)
        labelMemo.removeAll(keepingCapacity: true)
        return index
    }

    /// `RepeaterResolver.resolve(...).map(\.label)`, memoized. `index` must
    /// come from `index(for:)` on this cache, so a rebuild clears the memo.
    func labels(for prefixes: [String], in index: RepeaterResolver.Index, receiver: (latitude: Double, longitude: Double)?) -> [String] {
        let key = prefixes.joined(separator: ",") + "|" + (receiver.map { "\($0.latitude),\($0.longitude)" } ?? "-")
        if let hit = labelMemo[key] { return hit }
        if labelMemo.count > 4_000 { labelMemo.removeAll(keepingCapacity: true) }
        let labels = RepeaterResolver.resolve(prefixes, in: index, receiver: receiver).map(\.label)
        labelMemo[key] = labels
        return labels
    }
}
