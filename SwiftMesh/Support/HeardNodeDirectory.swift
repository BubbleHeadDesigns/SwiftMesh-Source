//
//  HeardNodeDirectory.swift
//  SwiftMesh
//
//  Every node this phone has heard advertise — key, name, type, position —
//  kept on the phone, independent of the companion's own contact table.
//  That table is limited in size and, with auto-add off, never learns most
//  of the repeaters the radio hears every day, so path hops used to show as
//  bare hex. Adverts carry everything needed to name them; this keeps it.
//

import Foundation
import MeshCore

/// The parts of an advert packet's payload this app uses. Layout (MeshCore
/// firmware): public key (32), timestamp (4), signature (64), then app data:
/// a flags byte — low nibble the node type (1 companion, 2 repeater, 3 room,
/// 4 sensor); 0x10 latitude and longitude follow (int32 LE, millionths of a
/// degree); 0x20 and 0x40 two-byte feature fields follow; 0x80 the rest is
/// the name (UTF-8).
struct AdvertRecord: Equatable {
    let publicKeyHex: String
    let typeRawValue: UInt8
    let latitude: Double?
    let longitude: Double?
    let name: String?

    init?(payload: Data) {
        let bytes = [UInt8](payload)
        let appDataStart = 32 + 4 + 64
        guard bytes.count > appDataStart else { return nil }
        publicKeyHex = Data(bytes[0..<32]).hexString.lowercased()

        let flags = bytes[appDataStart]
        typeRawValue = flags & 0x0F
        var offset = appDataStart + 1

        func int32(at index: Int) -> Int32 {
            Int32(bitPattern: UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8 | UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 24)
        }
        if flags & 0x10 != 0 {
            guard bytes.count >= offset + 8 else { return nil }
            let lat = Double(int32(at: offset)) / 1_000_000
            let lon = Double(int32(at: offset + 4)) / 1_000_000
            offset += 8
            let valid = (-90...90).contains(lat) && (-180...180).contains(lon) && (lat != 0 || lon != 0)
            latitude = valid ? lat : nil
            longitude = valid ? lon : nil
        } else {
            latitude = nil
            longitude = nil
        }
        if flags & 0x20 != 0 { offset += 2 }
        if flags & 0x40 != 0 { offset += 2 }
        if flags & 0x80 != 0, offset < bytes.count {
            let raw = String(decoding: bytes[offset...].prefix { $0 != 0 }, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            name = raw.isEmpty ? nil : raw
        } else {
            name = nil
        }
    }
}

@MainActor
final class HeardNodeDirectory {
    static let shared = HeardNodeDirectory()

    struct Entry: Codable, Equatable {
        var publicKeyHex: String
        var name: String
        var typeRawValue: UInt8
        var latitude: Double?
        var longitude: Double?
        var lastHeard: Date
        /// Hops the latest advert travelled (flood path length), when
        /// known. The node's own pending-contact push carries no route, so
        /// this is how Pending Approval can tell a node was beyond Max Hops.
        var hopCount: Int?
    }

    /// Keeps the file small: entries not heard for this long are dropped.
    private static let maxAge: TimeInterval = 60 * 24 * 3600
    private static let capacity = 5000

    private(set) var entries: [String: Entry] = [:]
    /// Bumped on every change, so caches built from `entries` (see
    /// RepeaterIndexCache) know to rebuild.
    private(set) var revision = 0
    private var saveTask: Task<Void, Never>?
    private let fileURL: URL?

    init(fileURL: URL? = HeardNodeDirectory.defaultFileURL) {
        self.fileURL = fileURL
        load()
    }

    nonisolated private static var defaultFileURL: URL? {
        try? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("heard-nodes.json")
    }

    /// Records a heard advert. Nameless adverts still refresh an existing
    /// entry's time and position but don't create one — a hop can't be named
    /// from them.
    /// - Parameter hopCount: Hops this copy of the advert travelled. The
    ///   same advert arrives by several paths within seconds; the shortest
    ///   is how far the node really is.
    func record(_ advert: AdvertRecord, hopCount: Int? = nil, at date: Date = .now) {
        var entry = entries[advert.publicKeyHex]
        if entry == nil {
            guard let name = advert.name else { return }
            entry = Entry(publicKeyHex: advert.publicKeyHex, name: name, typeRawValue: advert.typeRawValue, lastHeard: date)
        }
        // Equal timestamps are possible when several copies arrive in one batch.
        guard var updated = entry, date >= updated.lastHeard else { return }
        if let name = advert.name { updated.name = name }
        updated.typeRawValue = advert.typeRawValue
        if let latitude = advert.latitude, let longitude = advert.longitude {
            updated.latitude = latitude
            updated.longitude = longitude
        }
        if date.timeIntervalSince(updated.lastHeard) >= 30 {
            // A new direct-routed advert supplies no flood hop estimate.
            updated.hopCount = hopCount
        } else if let hopCount {
            updated.hopCount = min(updated.hopCount ?? hopCount, hopCount)
        }
        updated.lastHeard = date
        let previous = entries[advert.publicKeyHex]
        guard updated != previous else { return }
        entries[advert.publicKeyHex] = updated
        // Indexes built from this (RepeaterIndexCache) only care who is
        // where, not when they were last heard; bumping on every repeat
        // advert rebuilt them for nothing.
        if previous == nil || previous?.name != updated.name || previous?.typeRawValue != updated.typeRawValue
            || previous?.latitude != updated.latitude || previous?.longitude != updated.longitude {
            revision += 1
        }
        // The cap used to apply only in save(), which a busy mesh could
        // keep postponing (below); trim here once it's clearly over.
        if entries.count > Self.capacity + 100 { trimToCapacity() }
        scheduleSave()
    }

    private func trimToCapacity() {
        let history = RouteHistory.shared
        let keep = DiscoveryRanking.retained(Array(entries.values), limit: Self.capacity,
            routes: history.routes, here: history.retentionOrigin, now: .now)
        revision += 1
        entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.publicKeyHex, $0) })
    }

    func entry(forKeyHex keyHex: String) -> Entry? {
        entries[keyHex.lowercased()]
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        let cutoff = Date.now.addingTimeInterval(-Self.maxAge)
        entries = Dictionary(decoded.filter { $0.lastHeard > cutoff }.map { ($0.publicKeyHex, $0) }, uniquingKeysWith: { a, b in
            a.lastHeard > b.lastHeard ? a : b
        })
        if entries.count > Self.capacity { trimToCapacity() }
    }

    /// Coalesces a burst of adverts into one write, at most every 5 s. The
    /// timer isn't restarted by later adverts: on a busy mesh (one every
    /// few seconds) a restarting timer never fired, so nothing was saved
    /// and a kill lost everything heard since launch.
    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self else { return }
            self.saveTask = nil
            self.save()
        }
    }

    private func save() {
        guard let fileURL else { return }
        if entries.count > Self.capacity { trimToCapacity() }
        let payload = Array(entries.values)
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(payload) else { return }
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
