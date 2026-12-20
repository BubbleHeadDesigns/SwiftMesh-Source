//
//  OfflineRegionDownloaderTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

struct OfflineRegionDownloaderTests {
    @Test func tileForKnownCoordinate() {
        // Zoom 0 is one tile; at zoom 1, (lat 0+, lon 0+) is the top-right tile.
        #expect(TileMath.tile(latitude: 10, longitude: 10, zoom: 0) == (0, 0))
        #expect(TileMath.tile(latitude: 10, longitude: 10, zoom: 1) == (1, 0))
        #expect(TileMath.tile(latitude: -10, longitude: -10, zoom: 1) == (0, 1))
        // Denver at zoom 10 (checked against the slippy-map formula).
        #expect(TileMath.tile(latitude: 39.7392, longitude: -104.9903, zoom: 10) == (213, 388))
    }

    @Test func rangesCoverTheBoxAtEachZoom() {
        let ranges = TileMath.ranges(south: 39.6, west: -105.1, north: 39.8, east: -104.9, zooms: 10...12)
        #expect(ranges.map(\.zoom) == [10, 11, 12])
        #expect(ranges.allSatisfy { $0.count >= 1 })
        #expect(ranges[2].count >= ranges[0].count)
    }

    @Test func tmsRowFlipsY() {
        #expect(TileMath.tmsRow(y: 0, zoom: 1) == 1)
        #expect(TileMath.tmsRow(y: 388, zoom: 10) == 635)
    }

    @Test func urlTemplateSubstitution() {
        let url = TileMath.url(template: "https://tiles.example/{z}/{y}/{x}.png", zoom: 3, x: 4, y: 5)
        #expect(url?.absoluteString == "https://tiles.example/3/5/4.png")
    }

    @Test func writtenPackReadsBack() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("writer-\(UUID()).mbtiles")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try #require(MBTilesWriter(url: url, name: "Test", bounds: (-105.1, 39.6, -104.9, 39.8), zooms: 10...10, format: "png"))
        writer.addTile(zoom: 10, x: 213, y: 388, data: Data([1, 2, 3]))
        writer.finish()
        let reader = try #require(MBTilesReader(url: url))
        #expect(reader.minZoom == 10)
        #expect(reader.maxZoom == 10)
        #expect(reader.displayName == "Test")
    }
}
