//
//  MBTilesOverlay.swift
//  SwiftMesh
//
//  Serves tiles from an imported MBTiles pack to MKMapView.
//

import MapKit

final class MBTilesOverlay: MKTileOverlay {
    let reader: MBTilesReader
    private let cachedBoundingMapRect: MKMapRect?

    init(reader: MBTilesReader) {
        self.reader = reader
        self.cachedBoundingMapRect = reader.boundingRegion.map(MKMapRect.init(region:))
        super.init(urlTemplate: nil)
        canReplaceMapContent = true
        if let minZoom = reader.minZoom { minimumZ = minZoom }
        if let maxZoom = reader.maxZoom { maximumZ = maxZoom }
    }

    // `boundingMapRect` is get-only on MKTileOverlay — a subclass narrows
    // it by overriding the getter, not by assigning in init.
    override var boundingMapRect: MKMapRect {
        cachedBoundingMapRect ?? super.boundingMapRect
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping @Sendable (Data?, Error?) -> Void) {
        // MKTileOverlay may call this from multiple background queues
        // concurrently; MBTilesReader.tileData serializes its own access,
        // so this closure just needs to get off whatever queue MapKit
        // called on before touching the (synchronous, blocking) reader.
        DispatchQueue.global(qos: .userInitiated).async { [reader] in
            result(reader.tileData(z: path.z, x: path.x, y: path.y), nil)
        }
    }
}

private extension MKMapRect {
    init(region: MKCoordinateRegion) {
        let topLeft = CLLocationCoordinate2D(
            latitude: region.center.latitude + region.span.latitudeDelta / 2,
            longitude: region.center.longitude - region.span.longitudeDelta / 2
        )
        let bottomRight = CLLocationCoordinate2D(
            latitude: region.center.latitude - region.span.latitudeDelta / 2,
            longitude: region.center.longitude + region.span.longitudeDelta / 2
        )
        let a = MKMapPoint(topLeft)
        let b = MKMapPoint(bottomRight)
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}
