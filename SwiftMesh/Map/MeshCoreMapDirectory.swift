//
//  MeshCoreMapDirectory.swift
//  SwiftMesh
//
//  Optional (Map Options › Use MeshCore Map for Paths, off by default):
//  repeaters and room servers from the official MeshCore map
//  (map.meshcore.io), used only to place path hops that the companion's
//  contacts and this device's heard adverts can't.
//
//  A path hop is just the first byte or two of a repeater's key, so the
//  map is filtered hard before it's used: repeaters and rooms only, within
//  `radiusKm` of the connected node, and on the same frequency, bandwidth
//  and spreading factor (a repeater on other settings can't have relayed
//  the packet). Anything still ambiguous is resolved as an estimate and
//  shown as one ("Name?", a dashed line), never as a known hop.
//
//  The map publishes the whole world in one ~20 MB (compressed) download
//  with no filtering on its side, and no documented terms or rate limits,
//  so this fetches at most weekly (or when asked), keeps only the nearby
//  matches on disk, and fails quietly. Nothing is uploaded.
//

import Foundation
import Observation

@MainActor
@Observable
final class MeshCoreMapDirectory {
    static let shared = MeshCoreMapDirectory()

    static let enabledKey = "useMeshCoreMapForPaths"
    nonisolated static let sourceURL = URL(string: "https://map.meshcore.io/api/v1/nodes")!
    nonisolated static let radiusKm: Double = 300
    static let refreshInterval: TimeInterval = 7 * 24 * 3600

    struct Entry: Codable, Equatable, Sendable {
        let keyHex: String
        let name: String
        let typeRawValue: UInt8
        let latitude: Double
        let longitude: Double
        let lastAdvert: Date?
    }

    /// Where the list was filtered for, so moving far or changing radio
    /// settings triggers a fresh filter.
    struct Filter: Codable, Equatable, Sendable {
        let latitude: Double
        let longitude: Double
        let frequencyMHz: Double
        let bandwidthKHz: Double
        let spreadingFactor: Int
        /// `radiusKm` normally; wider with Show Mesh-Wide Traffic on, so
        /// distant observers and the repeaters near them can be placed.
        var radiusKm: Double = MeshCoreMapDirectory.radiusKm
    }

    /// The radius with Show Mesh-Wide Traffic on.
    nonisolated static let meshWideRadiusKm: Double = 1500

    private struct Stored: Codable {
        let updatedAt: Date
        let filter: Filter
        let entries: [Entry]
    }

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    private(set) var entries: [Entry] = []
    private(set) var updatedAt: Date?
    private(set) var filter: Filter?
    private(set) var isUpdating = false
    private(set) var lastFailed = false
    /// Bumped whenever `entries` changes, for RepeaterIndexCache.
    private(set) var revision = 0

    private init() {
        guard let url = Self.cacheURL,
              let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        entries = stored.entries
        updatedAt = stored.updatedAt
        filter = stored.filter
    }

    /// Entries the resolver should use right now (none when switched off).
    var activeEntries: [Entry] {
        Self.isEnabled ? entries : []
    }

    /// Fetches when on and the stored list is missing, a week old, or was
    /// filtered for somewhere else or other radio settings.
    func refreshIfNeeded(for wanted: Filter) {
        guard Self.isEnabled, !isUpdating else { return }
        // A failed attempt (offline, site down) isn't retried for a while:
        // each try is a 20 MB download, and this is called whenever the Map
        // appears or the filter changes.
        if let lastFailedAt, Date.now.timeIntervalSince(lastFailedAt) < Self.retryAfterFailure { return }
        let stale = updatedAt.map { Date.now.timeIntervalSince($0) > Self.refreshInterval } ?? true
        let moved = filter.map { !Self.sameArea($0, wanted) } ?? true
        guard stale || moved else { return }
        Task { await refresh(for: wanted) }
    }

    private static let retryAfterFailure: TimeInterval = 15 * 60
    private var lastFailedAt: Date?

    func refresh(for wanted: Filter) async {
        guard !isUpdating else { return }
        isUpdating = true
        defer { isUpdating = false }
        do {
            let filtered = try await Self.download(filter: wanted)
            entries = filtered
            updatedAt = .now
            filter = wanted
            lastFailed = false
            lastFailedAt = nil
            revision += 1
            let stored = Stored(updatedAt: .now, filter: wanted, entries: filtered)
            if let url = Self.cacheURL, let data = try? JSONEncoder().encode(stored) {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: url, options: .atomic)
            }
        } catch {
            lastFailed = true
            lastFailedAt = .now
        }
    }

    /// Forgets the downloaded list (when the option is turned off).
    func clear() {
        entries = []
        updatedAt = nil
        filter = nil
        revision += 1
        if let url = Self.cacheURL { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: - Download and filtering

    private static var cacheURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MeshCoreMap", isDirectory: true)
            .appendingPathComponent("repeaters.json")
    }

    nonisolated private static func download(filter: Filter) async throws -> [Entry] {
        var request = URLRequest(url: sourceURL, timeoutInterval: 120)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // To a temporary file rather than into memory: the world list is
        // ~60 MB uncompressed.
        let (file, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try await Task.detached(priority: .utility) {
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            return try nearbyRelays(in: data, filter: filter)
        }.value
    }

    /// Repeaters and rooms within `radiusKm` of the filter's centre whose
    /// published radio settings match. Nodes that don't publish settings
    /// are kept (they may still match).
    nonisolated static func nearbyRelays(in data: Data, filter: Filter) throws -> [Entry] {
        let nodes = try JSONDecoder().decode([TolerantNode].self, from: data)
        let dateParser = ISO8601DateFormatter()
        dateParser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return nodes.compactMap { node -> Entry? in
            guard let key = node.publicKey?.lowercased(), key.count >= 2,
                  let type = node.type, type == 2 || type == 3,
                  let lat = node.latitude, let lon = node.longitude,
                  lat != 0 || lon != 0,
                  distanceKm(filter.latitude, filter.longitude, lat, lon) <= filter.radiusKm,
                  radioMatches(node, filter)
            else { return nil }
            return Entry(
                keyHex: key,
                name: node.name ?? "",
                typeRawValue: UInt8(type),
                latitude: lat,
                longitude: lon,
                lastAdvert: node.lastAdvert.flatMap { dateParser.date(from: $0) }
            )
        }
    }

    nonisolated static func radioMatches(_ node: TolerantNode, _ filter: Filter) -> Bool {
        if let freq = node.frequency, abs(freq - filter.frequencyMHz) > 0.01 { return false }
        if let bw = node.bandwidth, abs(bw - filter.bandwidthKHz) > 0.1 { return false }
        if let sf = node.spreadingFactor, sf != filter.spreadingFactor { return false }
        return true
    }

    /// Whether a list filtered for `stored` still serves `wanted`: same
    /// radio settings, the centre within a sixth of the radius, and a
    /// radius at least as wide (a 1,500 km list covers a 300 km request,
    /// so toggling Show Mesh-Wide Traffic off doesn't re-download).
    nonisolated static func sameArea(_ stored: Filter, _ wanted: Filter) -> Bool {
        let a = stored, b = wanted
        return a.radiusKm >= b.radiusKm
            && distanceKm(a.latitude, a.longitude, b.latitude, b.longitude) <= b.radiusKm / 6
            && abs(a.frequencyMHz - b.frequencyMHz) <= 0.01
            && abs(a.bandwidthKHz - b.bandwidthKHz) <= 0.1
            && a.spreadingFactor == b.spreadingFactor
    }

    nonisolated static func distanceKm(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = 6371.0
        let dLat = (lat2 - lat1) * .pi / 180
        let dLon = (lon2 - lon1) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1 * .pi / 180) * cos(lat2 * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(a)))
    }

    /// One node as the map publishes it. Every field is optional and a
    /// field of an unexpected type is treated as missing, so one odd entry
    /// (or a new field type) can't fail the whole list.
    struct TolerantNode: Decodable, Sendable {
        let publicKey: String?
        let name: String?
        let type: Int?
        let latitude: Double?
        let longitude: Double?
        let lastAdvert: String?
        let frequency: Double?
        let bandwidth: Double?
        let spreadingFactor: Int?

        private enum CodingKeys: String, CodingKey {
            case publicKey = "public_key", name = "adv_name", type
            case latitude = "adv_lat", longitude = "adv_lon"
            case lastAdvert = "last_advert", params
        }

        private enum ParamKeys: String, CodingKey { case freq, bw, sf }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            publicKey = try? c.decodeIfPresent(String.self, forKey: .publicKey)
            name = try? c.decodeIfPresent(String.self, forKey: .name)
            type = try? c.decodeIfPresent(Int.self, forKey: .type)
            latitude = try? c.decodeIfPresent(Double.self, forKey: .latitude)
            longitude = try? c.decodeIfPresent(Double.self, forKey: .longitude)
            lastAdvert = try? c.decodeIfPresent(String.self, forKey: .lastAdvert)
            let params = try? c.nestedContainer(keyedBy: ParamKeys.self, forKey: .params)
            frequency = (try? params?.decodeIfPresent(Double.self, forKey: .freq)) ?? nil
            bandwidth = (try? params?.decodeIfPresent(Double.self, forKey: .bw)) ?? nil
            spreadingFactor = (try? params?.decodeIfPresent(Int.self, forKey: .sf)) ?? nil
        }
    }
}
