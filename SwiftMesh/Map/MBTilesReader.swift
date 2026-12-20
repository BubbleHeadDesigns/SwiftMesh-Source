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
        guard tableExists("tiles") else {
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
            case "minzoom": minZoom = Int(value)
            case "maxzoom": maxZoom = Int(value)
            case "bounds": boundsString = value
            case "name": displayName = value
            default: break
            }
        }
        guard let boundsString else { return }
        let parts = boundsString.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4 else { return }
        let (minLon, minLat, maxLon, maxLat) = (parts[0], parts[1], parts[2], parts[3])
        boundingRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(latitudeDelta: max(maxLat - minLat, 0.01), longitudeDelta: max(maxLon - minLon, 0.01))
        )
    }

    /// `y` is standard XYZ/slippy-map row order (what MKTileOverlayPath
    /// uses); MBTiles stores rows in TMS order (flipped), hence the flip.
    func tileData(z: Int, x: Int, y: Int) -> Data? {
        queue.sync {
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
