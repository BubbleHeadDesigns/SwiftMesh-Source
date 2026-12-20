//
//  Basemap.swift
//  SwiftMesh
//
//  Online basemap tile sources (Map Options > Basemap) — distinct from
//  offline MBTiles packs (a self-contained local file with its own bounding
//  region); a basemap is a live network tile source that replaces Apple's
//  default map tiles everywhere, the way mesh-client's basemap picker does.
//  Mutually exclusive with an active offline pack — MapTabView clears
//  whichever one isn't selected.
//

import Foundation
import MapKit

enum Basemap {
    /// USGS's own public tile endpoint for "US Topo" — the National Map's
    /// documented ArcGIS REST tile service, not anything specific to any
    /// particular client. US coverage only; outside that extent the
    /// service returns blank tiles, same as any other bounded basemap.
    static let usgsTopoURLTemplate = "https://basemap.nationalmap.gov/arcgis/rest/services/USGSTopo/MapServer/tile/{z}/{y}/{x}"

    /// Builds a tile overlay that fully replaces Apple's base tiles —
    /// `canReplaceMapContent` is what makes that happen, same flag
    /// `MBTilesOverlay` already sets for an imported offline pack.
    static func tileOverlay(urlTemplate: String) -> MKTileOverlay {
        let overlay = MKTileOverlay(urlTemplate: urlTemplate)
        overlay.canReplaceMapContent = true
        return overlay
    }
}
