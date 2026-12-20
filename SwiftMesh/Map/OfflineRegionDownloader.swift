//
//  OfflineRegionDownloader.swift
//  SwiftMesh
//
//  "Download Area for Offline Use": fetches every tile covering a map
//  region, over a zoom range, from an XYZ tile source and writes them into
//  a new MBTiles pack in the same folder imported packs use, so it opens
//  like any other offline map.
//
//  Only sources that allow bulk download are offered: USGS's National Map
//  services (public domain) and the user's own custom sources. Apple's
//  tiles can't be exported, and OpenStreetMap's public servers forbid
//  bulk prefetching, so neither is a choice.
//

import Foundation
import MapKit
import SQLite3

enum TileMath {
    struct TileRange: Equatable {
        let zoom: Int
        let xs: ClosedRange<Int>
        let ys: ClosedRange<Int>
        var count: Int { xs.count * ys.count }
    }

    /// Web-Mercator tile containing a coordinate at `zoom` (XYZ, y down).
    static func tile(latitude: Double, longitude: Double, zoom: Int) -> (x: Int, y: Int) {
        let n = Double(1 << zoom)
        let lat = min(max(latitude, -85.05112878), 85.05112878) * .pi / 180
        let x = Int(((longitude + 180) / 360 * n).rounded(.down))
        let y = Int(((1 - log(tan(lat) + 1 / cos(lat)) / .pi) / 2 * n).rounded(.down))
        let maxIndex = (1 << zoom) - 1
        return (min(max(x, 0), maxIndex), min(max(y, 0), maxIndex))
    }

    static func ranges(south: Double, west: Double, north: Double, east: Double, zooms: ClosedRange<Int>) -> [TileRange] {
        zooms.map { zoom in
            let topLeft = tile(latitude: north, longitude: west, zoom: zoom)
            let bottomRight = tile(latitude: south, longitude: east, zoom: zoom)
            return TileRange(zoom: zoom, xs: topLeft.x...max(topLeft.x, bottomRight.x), ys: topLeft.y...max(topLeft.y, bottomRight.y))
        }
    }

    static func ranges(for region: MKCoordinateRegion, zooms: ClosedRange<Int>) -> [TileRange] {
        let center = region.center, span = region.span
        return ranges(south: center.latitude - span.latitudeDelta / 2, west: center.longitude - span.longitudeDelta / 2,
                      north: center.latitude + span.latitudeDelta / 2, east: center.longitude + span.longitudeDelta / 2,
                      zooms: zooms)
    }

    /// MBTiles stores rows bottom-up (TMS).
    static func tmsRow(y: Int, zoom: Int) -> Int {
        (1 << zoom) - 1 - y
    }

    static func url(template: String, zoom: Int, x: Int, y: Int) -> URL? {
        URL(string: template
            .replacingOccurrences(of: "{z}", with: "\(zoom)")
            .replacingOccurrences(of: "{x}", with: "\(x)")
            .replacingOccurrences(of: "{y}", with: "\(y)"))
    }
}

/// Writes a fresh MBTiles file. Not shared across threads: the downloader
/// only touches it from its own actor.
final class MBTilesWriter {
    private var db: OpaquePointer?
    private var insert: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init?(url: URL, name: String, bounds: (west: Double, south: Double, east: Double, north: Double), zooms: ClosedRange<Int>, format: String) {
        try? FileManager.default.removeItem(at: url)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { sqlite3_close(db); return nil }
        let schema = """
        CREATE TABLE metadata (name TEXT, value TEXT);
        CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB);
        CREATE UNIQUE INDEX tile_index ON tiles (zoom_level, tile_column, tile_row);
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { close(); return nil }
        let metadata = [
            ("name", name), ("type", "baselayer"), ("version", "1"), ("format", format),
            ("minzoom", "\(zooms.lowerBound)"), ("maxzoom", "\(zooms.upperBound)"),
            ("bounds", "\(bounds.west),\(bounds.south),\(bounds.east),\(bounds.north)"),
        ]
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO metadata (name, value) VALUES (?, ?)", -1, &statement, nil) == SQLITE_OK else { close(); return nil }
        for (key, value) in metadata {
            sqlite3_bind_text(statement, 1, key, -1, Self.transient)
            sqlite3_bind_text(statement, 2, value, -1, Self.transient)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                sqlite3_finalize(statement)
                close()
                return nil
            }
            sqlite3_reset(statement)
        }
        sqlite3_finalize(statement)
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO tiles VALUES (?, ?, ?, ?)", -1, &insert, nil) == SQLITE_OK else { close(); return nil }
        guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { close(); return nil }
    }

    @discardableResult
    func addTile(zoom: Int, x: Int, y: Int, data: Data) -> Bool {
        guard let insert, !data.isEmpty, data.count <= Int32.max, (0...30).contains(zoom),
              (0..<(1 << zoom)).contains(x), (0..<(1 << zoom)).contains(y) else { return false }
        defer { sqlite3_reset(insert); sqlite3_clear_bindings(insert) }
        sqlite3_bind_int(insert, 1, Int32(zoom))
        sqlite3_bind_int(insert, 2, Int32(x))
        sqlite3_bind_int(insert, 3, Int32(TileMath.tmsRow(y: y, zoom: zoom)))
        let bound = data.withUnsafeBytes { sqlite3_bind_blob(insert, 4, $0.baseAddress, Int32(data.count), Self.transient) }
        return bound == SQLITE_OK && sqlite3_step(insert) == SQLITE_DONE
    }

    @discardableResult
    func finish() -> Bool {
        defer { close() }
        guard let db else { return false }
        return sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK
    }

    private func close() {
        if insert != nil { sqlite3_finalize(insert); insert = nil }
        if db != nil { sqlite3_close(db); db = nil }
    }

    deinit { close() }
}

struct OfflineTileSource: Identifiable, Hashable {
    let name: String
    let urlTemplate: String
    var id: String { urlTemplate }

    static let usgsImageryURLTemplate = "https://basemap.nationalmap.gov/arcgis/rest/services/USGSImageryOnly/MapServer/tile/{z}/{y}/{x}"

    static func available(custom: [CustomTileSource]) -> [OfflineTileSource] {
        [
            OfflineTileSource(name: String(localized: "USGS Topo (US)"), urlTemplate: Basemap.usgsTopoURLTemplate),
            OfflineTileSource(name: String(localized: "USGS Imagery (US)"), urlTemplate: usgsImageryURLTemplate),
        ] + custom.map { OfflineTileSource(name: $0.name, urlTemplate: $0.urlTemplate) }
    }
}

@MainActor
@Observable
final class OfflineRegionDownloader {
    /// Hard cap so a too-wide area or deep zoom can't hammer a tile server.
    static let maxTiles = 20_000
    /// Rough average for estimating size (USGS topo tiles measured ~33 KB).
    static let estimatedBytesPerTile = 30_000

    private(set) var completed = 0
    private(set) var failed = 0
    private(set) var total = 0
    private(set) var isRunning = false
    private var task: Task<URL?, Never>?

    func download(region: MKCoordinateRegion, zooms: ClosedRange<Int>, source: OfflineTileSource, name: String, into directory: URL) async -> URL? {
        let ranges = TileMath.ranges(for: region, zooms: zooms)
        total = ranges.reduce(0) { $0 + $1.count }
        completed = 0
        failed = 0
        guard total > 0, total <= Self.maxTiles else { return nil }
        isRunning = true
        defer { isRunning = false }

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeName = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        let destination = directory.appendingPathComponent(safeName.isEmpty ? "Offline Area" : safeName).appendingPathExtension("mbtiles")
        let partial = directory.appendingPathComponent(".\(UUID()).partial")
        defer { try? FileManager.default.removeItem(at: partial) }
        let center = region.center, span = region.span
        let bounds = (west: center.longitude - span.longitudeDelta / 2, south: center.latitude - span.latitudeDelta / 2,
                      east: center.longitude + span.longitudeDelta / 2, north: center.latitude + span.latitudeDelta / 2)
        let format = source.urlTemplate.lowercased().contains(".png") ? "png" : "jpg"
        guard let writer = MBTilesWriter(url: partial, name: name, bounds: bounds, zooms: zooms, format: format) else { return nil }

        let coordinates = ranges.flatMap { range in range.xs.flatMap { x in range.ys.map { y in (range.zoom, x, y) } } }
        let session = Self.session
        let template = source.urlTemplate
        await withTaskGroup(of: (Int, Int, Int, Data?).self) { group in
            var iterator = coordinates.makeIterator()
            // Four at a time: quick enough, and polite to the server.
            for _ in 0..<4 {
                guard let (zoom, x, y) = iterator.next() else { break }
                group.addTask { await (zoom, x, y, Self.fetch(template: template, zoom: zoom, x: x, y: y, session: session)) }
            }
            while let (zoom, x, y, data) = await group.next() {
                if Task.isCancelled { group.cancelAll(); break }
                if let data, writer.addTile(zoom: zoom, x: x, y: y, data: data) {
                    completed += 1
                } else { failed += 1 }
                if let (zoom, x, y) = iterator.next() {
                    group.addTask { await (zoom, x, y, Self.fetch(template: template, zoom: zoom, x: x, y: y, session: session)) }
                }
            }
        }
        guard writer.finish(), !Task.isCancelled, completed > 0 else { return nil }
        // A partial refresh must not destroy a previously usable pack.
        let target = failed > 0 && FileManager.default.fileExists(atPath: destination.path)
            ? directory.appendingPathComponent("\(destination.deletingPathExtension().lastPathComponent) (partial \(UUID().uuidString.prefix(8))).mbtiles")
            : destination
        do {
            try OfflinePack.publish(partial, to: target)
            return target
        } catch { return nil }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.httpAdditionalHeaders = ["User-Agent": "SwiftMesh offline map download"]
        return URLSession(configuration: configuration)
    }()

    nonisolated private static func fetch(template: String, zoom: Int, x: Int, y: Int, session: URLSession) async -> Data? {
        guard let url = TileMath.url(template: template, zoom: zoom, x: x, y: y) else { return nil }
        for _ in 0..<2 {
            if let (data, response) = try? await session.data(from: url),
               (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty {
                return data
            }
        }
        return nil
    }
}
