//
//  OfflineRegionDownloaderTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
import MapKit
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

extension OfflineRegionDownloaderTests {
    @Test func offlineHitMissAndReplacement() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("new.mbtiles")
        let target = dir.appendingPathComponent("old.mbtiles")
        func write(_ byte: UInt8) throws {
            let writer = try #require(MBTilesWriter(url: source, name: "Test", bounds: (-1, -1, 1, 1), zooms: 2...2, format: "png"))
            #expect(writer.addTile(zoom: 2, x: 1, y: 0, data: Data([byte])))
            #expect(!writer.addTile(zoom: 2, x: 5, y: 0, data: Data([byte])))
            #expect(writer.finish())
            try OfflinePack.install(from: source, to: target)
        }
        try write(42)
        let old = try #require(MBTilesReader(url: target))
        #expect(old.tileData(z: 2, x: 1, y: 0) == Data([42]))
        #expect(old.tileData(z: 2, x: 1, y: 3) == nil)
        #expect(old.tileData(z: Int.max, x: -1, y: Int.min) == nil)
        #expect(old.tileData(z: 1, x: Int.max, y: -1) == nil)
        try Data("invalid".utf8).write(to: source)
        #expect(throws: (any Error).self) { try OfflinePack.install(from: source, to: target) }
        #expect(MBTilesReader(url: target)?.tileData(z: 2, x: 1, y: 0) == Data([42]))
        try write(77)
        #expect(MBTilesReader(url: target)?.tileData(z: 2, x: 1, y: 0) == Data([77]))
        #expect(old.tileData(z: 2, x: 1, y: 0) == Data([42]))
        #expect(OfflinePack.restoredURL(path: "/prior/sandbox/old.mbtiles", directory: dir)?.path == target.path)
        #expect(OfflinePack.restoredURL(path: "/prior/missing.mbtiles", directory: dir) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 2)
    }

    @Test func offlineTerrainReusesExactPath() throws {
        let a = CLLocationCoordinate2D(latitude: 39, longitude: -105)
        let b = CLLocationCoordinate2D(latitude: 39.01, longitude: -105)
        let terrain = TerrainProfile(from: a, to: b, elevations: [100, 130, 100], fetchedAt: .now)
        #expect(terrain.matches(a, b))
        #expect(!terrain.matches(b, a))
        let low = try LineOfSightCalculator.recalculate(terrain, frequencyMHz: 915, txHeightM: 2, rxHeightM: 2)
        let high = try LineOfSightCalculator.recalculate(terrain, frequencyMHz: 915, txHeightM: 60, rxHeightM: 60)
        #expect(!low.isClear)
        #expect(high.isClear)
        #expect(high.terrain.fetchedAt == terrain.fetchedAt)
        #expect(throws: LineOfSightError.self) {
            try LineOfSightCalculator.recalculate(terrain, frequencyMHz: 0, txHeightM: 1, rxHeightM: 2)
        }
    }
}

private final class ElevationFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.host == "api.open-meteo.com",
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"elevation":[100,130,100]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension OfflineRegionDownloaderTests {
    @Test func terrainProvenanceAndFailedResponse() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ElevationFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let a = CLLocationCoordinate2D(latitude: 39, longitude: -105)
        let b = CLLocationCoordinate2D(latitude: 39.01, longitude: -105)
        let before = Date()
        let result = try await LineOfSightCalculator.analyze(from: a, to: b, frequencyMHz: 915,
                                                             txHeightM: 2, rxHeightM: 2, sampleCount: 3, session: session)
        #expect(result.terrain.fetchedAt >= before)
        #expect(result.terrain.matches(a, b))
        #expect(result.terrain.elevations == [100, 130, 100])
        await #expect(throws: LineOfSightError.self) {
            try await LineOfSightCalculator.analyze(from: a, to: b, frequencyMHz: 915, txHeightM: 2,
                                                     rxHeightM: 2, sampleCount: 4, session: session)
        }
    }
}
