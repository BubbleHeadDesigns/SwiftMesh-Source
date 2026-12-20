//
//  MBTilesReader.swift
//  SwiftMesh
//
//  Reads tiles from a standard MBTiles file (SQLite, `tiles` table keyed by
//  zoom/column/row, TMS row order) — the format several other MeshCore
//  clients (MeshCore SAR, others surveyed) use for genuine bundled offline
//  maps, unlike MapKit's own cache-only "offline" support (see
//  MapTabView.swift's older header note on why that's all MapKit's public
//  API allows on its own). SwiftUI's native `Map` view has no content
//  builder item for an arbitrary `MKTileOverlay` (checked directly against
//  the MapKit SDK interface before building this — nothing there), so
//  rendering an MBTiles pack needs MKMapView itself; see MeshMapView.swift,
//  which is now MapTabView's only rendering path (live and offline both).
//

import Foundation
import SQLite3
import Darwin
import MapKit

/// `@unchecked`: every stateful access (the sqlite3 handle and prepared
/// statement) is serialized through `queue.sync` in `tileData`, the only
/// method called off the initializing thread — genuinely safe to share
/// across MKTileOverlay's concurrent background queues, just not
/// something the compiler can verify on its own.
final class MBTilesReader: @unchecked Sendable {
    let url: URL
    private(set) var minZoom: Int?
    private(set) var maxZoom: Int?
    private(set) var boundingRegion: MKCoordinateRegion?
    private(set) var displayName: String?

    private var db: OpaquePointer?
    private var tileStatement: OpaquePointer?
    /// sqlite3 connections aren't safe for concurrent access from multiple
    /// threads at once; MKTileOverlay calls loadTile from background
    /// queues, potentially several in flight together, so every query is
    /// serialized through here rather than trusting SQLite's own locking
    /// under WAL/journal modes we don't control (an imported file's mode
    /// is whatever the tool that built it chose).
    private let queue = DispatchQueue(label: "dev.swiftmesh.mbtiles")

    init?(url: URL) {
        self.url = url
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            // sqlite3_open_v2 hands back a handle even on failure so the
            // error can be read; it still has to be closed.
            closeDatabase()
            return nil
        }
        // Packs are replaced as whole files. Pin one read snapshot so a
        // retired overlay never reopens a transaction against a changed path.
        guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK, tableExists("tiles") else {
            closeDatabase()
            return nil
        }
        let tileSQL = "SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=? LIMIT 1"
        guard sqlite3_prepare_v2(db, tileSQL, -1, &tileStatement, nil) == SQLITE_OK else {
            closeDatabase()
            return nil
        }
        loadMetadata()
    }

    deinit {
        sqlite3_finalize(tileStatement)
        closeDatabase()
    }

    /// Closes and nils the handle so a failed `init?` (which still runs
    /// `deinit`) can't close the same connection twice.
    private func closeDatabase() {
        guard let handle = db else { return }
        sqlite3_close(handle)
        db = nil
    }

    /// The MBTiles spec allows `tiles` (and `metadata`) to be either a table
    /// or a view — TileMill/mb-util output in particular exposes `tiles` as a
    /// view over `map`+`images`, and those packs were rejected at import
    /// while only `type='table'` was accepted here.
    private func tableExists(_ name: String) -> Bool {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE type IN ('table','view') AND name=?", -1, &stmt, nil) == SQLITE_OK else {
            return false
        }
        sqlite3_bind_text(stmt, 1, name, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func loadMetadata() {
        guard tableExists("metadata") else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT name, value FROM metadata", -1, &stmt, nil) == SQLITE_OK else { return }
        var boundsString: String?
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let namePtr = sqlite3_column_text(stmt, 0), let valuePtr = sqlite3_column_text(stmt, 1) else { continue }
            let name = String(cString: namePtr)
            let value = String(cString: valuePtr)
            switch name {
            case "minzoom": minZoom = Int(value).flatMap { (0...30).contains($0) ? $0 : nil }
            case "maxzoom": maxZoom = Int(value).flatMap { (0...30).contains($0) ? $0 : nil }
            case "bounds": boundsString = value
            case "name": displayName = value
            default: break
            }
        }
        if let minZoom, let maxZoom, minZoom > maxZoom {
            self.minZoom = nil
            self.maxZoom = nil
        }
        guard let boundsString else { return }
        let parts = boundsString.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4 else { return }
        let (minLon, minLat, maxLon, maxLat) = (parts[0], parts[1], parts[2], parts[3])
        guard (-180...180).contains(minLon), (-180...180).contains(maxLon), minLon < maxLon,
              (-90...90).contains(minLat), (-90...90).contains(maxLat), minLat < maxLat else { return }
        boundingRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(latitudeDelta: max(maxLat - minLat, 0.01), longitudeDelta: max(maxLon - minLon, 0.01))
        )
    }

    fileprivate var hasTiles: Bool {
        queue.sync {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            return sqlite3_prepare_v2(db, "SELECT 1 FROM tiles WHERE length(tile_data)>0 LIMIT 1", -1, &statement, nil) == SQLITE_OK &&
                sqlite3_step(statement) == SQLITE_ROW
        }
    }

    /// `y` is standard XYZ/slippy-map row order (what MKTileOverlayPath
    /// uses); MBTiles stores rows in TMS order (flipped), hence the flip.
    func tileData(z: Int, x: Int, y: Int) -> Data? {
        guard (0...30).contains(z), (0..<(1 << z)).contains(x), (0..<(1 << z)).contains(y) else { return nil }
        return queue.sync {
            let tmsRow = (1 << z) - 1 - y
            guard let tileStatement else { return nil }
            sqlite3_reset(tileStatement)
            sqlite3_clear_bindings(tileStatement)
            defer { sqlite3_reset(tileStatement) }
            sqlite3_bind_int(tileStatement, 1, Int32(z))
            sqlite3_bind_int(tileStatement, 2, Int32(x))
            sqlite3_bind_int(tileStatement, 3, Int32(tmsRow))
            guard sqlite3_step(tileStatement) == SQLITE_ROW,
                  let blob = sqlite3_column_blob(tileStatement, 0) else { return nil }
            let size = Int(sqlite3_column_bytes(tileStatement, 0))
            return Data(bytes: blob, count: size)
        }
    }
}

/// Stage and validate in the destination directory. A failed copy or open
/// leaves any existing pack and its active SQLite reader intact.
enum OfflinePack {
    static func install(from source: URL, to destination: URL) throws {
        let files = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID()).partial")
        defer { try? files.removeItem(at: staging) }
        try files.copyItem(at: source, to: staging)
        try publish(staging, to: destination)
    }

    static func publish(_ staging: URL, to destination: URL) throws {
        guard let pack = MBTilesReader(url: staging), pack.hasTiles else { throw CocoaError(.fileReadCorruptFile) }
        // Both paths are in the same directory. Swap the directory entry,
        // leaving in-flight SQLite reads on the original inode.
        guard rename(staging.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    // The sandbox root can change across installs. Only reopen from our own directory.
    static func restoredURL(path: String, directory: URL) -> URL? {
        let name = URL(fileURLWithPath: path).lastPathComponent
        guard !path.isEmpty, !name.isEmpty, name != "/", name != ".", name != ".." else { return nil }
        let candidate = directory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }
}
