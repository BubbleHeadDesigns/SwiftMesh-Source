//
//  MeshRadarTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
import CoreLocation
import MeshCore
@testable import SwiftMesh

@Suite("MeshRadar")
@MainActor
struct MeshRadarTests {
    private let here = CLLocationCoordinate2D(latitude: 35.69, longitude: -84.0)
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func node(_ id: String, lat: Double, lon: Double, type: ContactType = .repeater, ago: TimeInterval = 60) -> MeshRadar.Node {
        MeshRadar.Node(id: id, latitude: lat, longitude: lon, typeRawValue: type.rawValue, lastHeard: now.addingTimeInterval(-ago))
    }

    @Test("ranges round up to 1, 2 or 5 times a power of ten")
    func niceRanges() {
        #expect(MeshRadar.niceRange(above: 800) == 1000)
        #expect(MeshRadar.niceRange(above: 1000) == 1000)
        #expect(MeshRadar.niceRange(above: 1200) == 2000)
        #expect(MeshRadar.niceRange(above: 3100) == 5000)
        #expect(MeshRadar.niceRange(above: 7000) == 10000)
    }

    @Test("a node due north sits straight up, one due east straight right")
    func bearings() throws {
        let plot = MeshRadar.plot(here: here, nodes: [
            node("n", lat: 35.78, lon: -84.0),
            node("e", lat: 35.69, lon: -83.89),
        ], now: now)
        let north = try #require(plot.blips.first { $0.id == "n" })
        let east = try #require(plot.blips.first { $0.id == "e" })
        // Both are ~10 km out on a 20 km range (10.01 km rounds up).
        #expect(abs(north.x) < 0.01 && north.y > 0.4)
        #expect(abs(east.y) < 0.02 && east.x > 0.4)
    }

    @Test("nodes without a position or not heard in a day are left out")
    func filtering() {
        let plot = MeshRadar.plot(here: here, nodes: [
            node("nowhere", lat: 0, lon: 0),
            node("stale", lat: 35.7, lon: -84.0, ago: MeshRadar.window + 60),
            node("ok", lat: 35.7, lon: -84.0),
        ], now: now)
        #expect(plot.blips.map(\.id) == ["ok"])
    }

    @Test("a far-off outlier is pinned to the edge rather than setting the range")
    func outlierClamped() throws {
        var nodes = (0..<10).map { node("near\($0)", lat: 35.69 + Double($0) * 0.002, lon: -84.0) }
        nodes.append(node("far", lat: 40.0, lon: -84.0))
        let plot = MeshRadar.plot(here: here, nodes: nodes, now: now)
        #expect(plot.rangeMeters < 10_000)
        let far = try #require(plot.blips.first { $0.id == "far" })
        #expect(abs(hypot(far.x, far.y) - 1) < 0.001)
    }

    @Test("packets per minute are bucketed oldest first")
    func packetRate() {
        let times = [now.addingTimeInterval(-10), now.addingTimeInterval(-20), now.addingTimeInterval(-130), now.addingTimeInterval(-3600)]
        let counts = DashboardMetrics.packetsPerMinute(times, now: now, minutes: 5)
        #expect(counts == [0, 0, 1, 0, 2])
    }
}
