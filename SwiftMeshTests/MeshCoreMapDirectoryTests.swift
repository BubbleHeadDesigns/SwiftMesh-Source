//
//  MeshCoreMapDirectoryTests.swift
//  SwiftMeshTests
//
//  Using the MeshCore map to place path hops: which nodes are kept from
//  the map's list, that local knowledge always wins, and that guesses are
//  marked as guesses.
//

import Foundation
import Testing
import MapKit
import MeshCore
@testable import SwiftMesh

@Suite("MeshCore map for path hops")
struct MeshCoreMapDirectoryTests {
    /// Knoxville, TN; 910.525 MHz / 62.5 kHz / SF7.
    private let filter = MeshCoreMapDirectory.Filter(
        latitude: 35.96, longitude: -83.92, frequencyMHz: 910.525, bandwidthKHz: 62.5, spreadingFactor: 7
    )

    /// Shaped like map.meshcore.io/api/v1/nodes, with the oddities a
    /// public feed has: missing params, a wrong-typed field, no key.
    private let sample = #"""
    [
      {"public_key":"AB01","adv_name":"Near Repeater","type":2,"adv_lat":35.9,"adv_lon":-83.9,"last_advert":"2026-12-01T08:40:43.000Z","params":{"freq":910.525,"bw":62.5,"cr":5,"sf":7}},
      {"public_key":"ab02","adv_name":"Near Room","type":3,"adv_lat":36.0,"adv_lon":-84.0,"params":{"freq":910.525,"bw":62.5,"sf":7}},
      {"public_key":"ab03","adv_name":"No Params","type":2,"adv_lat":35.8,"adv_lon":-84.1},
      {"public_key":"ab04","adv_name":"Other Frequency","type":2,"adv_lat":35.9,"adv_lon":-83.9,"params":{"freq":869.525,"bw":250,"sf":11}},
      {"public_key":"ab05","adv_name":"Far Away","type":2,"adv_lat":51.5,"adv_lon":-0.1,"params":{"freq":910.525,"bw":62.5,"sf":7}},
      {"public_key":"ab06","adv_name":"Companion","type":1,"adv_lat":35.9,"adv_lon":-83.9},
      {"public_key":"ab07","adv_name":"Odd Type","type":"2","adv_lat":35.9,"adv_lon":-83.9},
      {"adv_name":"No Key","type":2,"adv_lat":35.9,"adv_lon":-83.9},
      {"public_key":"ab08","adv_name":"Null Island","type":2,"adv_lat":0,"adv_lon":0}
    ]
    """#

    @Test("Keeps nearby repeaters and rooms on the same radio settings, skips the rest")
    func filtering() throws {
        let entries = try MeshCoreMapDirectory.nearbyRelays(in: Data(sample.utf8), filter: filter)
        #expect(entries.map(\.keyHex) == ["ab01", "ab02", "ab03"])
        #expect(entries[0].name == "Near Repeater")
        #expect(entries[0].lastAdvert != nil)
    }

    @Test("A moved centre or other radio settings counts as a different area")
    func sameArea() {
        #expect(MeshCoreMapDirectory.sameArea(filter, filter))
        let nearby = MeshCoreMapDirectory.Filter(latitude: 36.0, longitude: -83.95, frequencyMHz: 910.525, bandwidthKHz: 62.5, spreadingFactor: 7)
        #expect(MeshCoreMapDirectory.sameArea(filter, nearby))
        let moved = MeshCoreMapDirectory.Filter(latitude: 40.7, longitude: -74.0, frequencyMHz: 910.525, bandwidthKHz: 62.5, spreadingFactor: 7)
        #expect(!MeshCoreMapDirectory.sameArea(filter, moved))
        let retuned = MeshCoreMapDirectory.Filter(latitude: 35.96, longitude: -83.92, frequencyMHz: 910.525, bandwidthKHz: 250, spreadingFactor: 7)
        #expect(!MeshCoreMapDirectory.sameArea(filter, retuned))
    }

    private func mapEntry(_ key: String, _ name: String, _ lat: Double, _ lon: Double) -> MeshCoreMapDirectory.Entry {
        .init(keyHex: key, name: name, typeRawValue: ContactType.repeater.rawValue, latitude: lat, longitude: lon, lastAdvert: nil)
    }

    private func heard(_ key: String, _ name: String, lat: Double? = nil, lon: Double? = nil) -> HeardNodeDirectory.Entry {
        HeardNodeDirectory.Entry(publicKeyHex: key, name: name, typeRawValue: ContactType.repeater.rawValue,
                                 latitude: lat, longitude: lon, lastHeard: .now)
    }

    @Test("A heard repeater without a position gets the map's, and stays certain")
    func mapFillsPosition() {
        let candidates = RepeaterResolver.candidates(contacts: [], heard: [heard("cd11", "Ridge")], map: [mapEntry("cd11", "Ridge (map)", 35.9, -83.9)])
        let index = RepeaterResolver.Index(candidates)
        let hop = RepeaterResolver.resolve(["cd"], in: index, receiver: nil)[0]
        #expect(hop.name == "Ridge")
        #expect(hop.isCertain)
        #expect(index.relays(matching: "cd").first?.latitude == 35.9)
    }

    @Test("Map repeaters are used only when nothing local matches, and never as certain")
    func localWins() {
        let candidates = RepeaterResolver.candidates(
            contacts: [],
            heard: [heard("ee01", "Local", lat: 35.9, lon: -83.9)],
            map: [mapEntry("ee02", "Mapped", 35.95, -83.95), mapEntry("ff01", "Only On Map", 36.0, -84.0)]
        )
        let index = RepeaterResolver.Index(candidates)
        #expect(index.relays(matching: "ee").map(\.name) == ["Local"])
        let hop = RepeaterResolver.resolve(["ff"], in: index, receiver: nil)[0]
        #expect(hop.name == "Only On Map")
        #expect(!hop.isCertain)
        #expect(hop.label == "Only On Map? (ff)")
    }

    @Test("On the map view, ambiguous hops are estimated only with the MeshCore map on")
    func estimates() throws {
        let candidates = RepeaterResolver.candidates(contacts: [], heard: [], map: [
            mapEntry("aa01", "West", 35.9, -84.3),
            mapEntry("aa02", "East", 35.9, -83.5),
            mapEntry("bb01", "Lone", 35.95, -83.9),
        ])
        let index = RepeaterResolver.Index(candidates)
        let start = TraceRoute.Point(latitude: 35.9, longitude: -83.55)
        let hash = Data([0xaa])

        #expect(MapHopLocator.locate(hash, in: index, after: start, allowEstimates: false) == nil)
        let east = try #require(MapHopLocator.locate(hash, in: index, after: start, allowEstimates: true))
        #expect(east.point == TraceRoute.Point(latitude: 35.9, longitude: -83.5))
        #expect(east.isEstimated)

        // A single map match is still a guess.
        let lone = try #require(MapHopLocator.locate(Data([0xbb]), in: index, after: nil, allowEstimates: true))
        #expect(lone.isEstimated)
        #expect(MapHopLocator.locate(Data([0xbb]), in: index, after: nil, allowEstimates: false) == nil)

        // Too far from the previous hop to be plausible.
        let faraway = TraceRoute.Point(latitude: 40.7, longitude: -74.0)
        #expect(MapHopLocator.locate(hash, in: index, after: faraway, allowEstimates: true) == nil)
    }

    /// Downloads the real list (≈20 MB). Off unless asked for:
    /// `TEST_RUNNER_LIVE_MESHCORE_MAP=1 xcodebuild test …`
    @Test("The live MeshCore map still parses and has repeaters near Knoxville",
          .enabled(if: ProcessInfo.processInfo.environment["LIVE_MESHCORE_MAP"] != nil))
    func liveFeed() async throws {
        let (data, response) = try await URLSession.shared.data(from: MeshCoreMapDirectory.sourceURL)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let entries = try MeshCoreMapDirectory.nearbyRelays(in: data, filter: filter)
        print("Live MeshCore map: \(entries.count) matching repeaters and rooms within \(MeshCoreMapDirectory.radiusKm) km")
        #expect(entries.count > 20)
        #expect(entries.allSatisfy { !$0.keyHex.isEmpty && ($0.typeRawValue == 2 || $0.typeRawValue == 3) })
    }
}

@MainActor
@Suite("Live map and discovery updates")
struct LiveMapAndDiscoveryTests {
    @Test func movingTwiceInOneMinuteUpdatesTheSamePin() throws {
        var node = HeardNodeDirectory.Entry(publicKeyHex: "ab", name: "Node", typeRawValue: 2,
                                            latitude: 35, longitude: -84, lastHeard: .now)
        var view = MeshMapView(overlay: nil, contacts: [], heardNodes: [node], waypoints: [],
                               trackPoints: [], heatmapCells: [], ownLocation: nil, recenterRequest: UUID(),
                               markerIcon: { _ in "" }, markerColor: { _ in .gray }, heatmapColor: { _ in .gray },
                               selectedContact: .constant(nil), visibleRegion: .constant(nil), initialRegion: nil,
                               isMeasuring: false, measurePoints: [], onMapTap: { _ in })
        let map = MKMapView()
        let coordinator = view.makeCoordinator()
        for longitude in [-84.0, -83.5, -83.0] {
            node.longitude = longitude
            view.heardNodes = [node]
            view.updateMapView(map, coordinator: coordinator)
            let pins = map.annotations.compactMap { $0 as? MeshMapView.HeardNodeAnnotation }
            #expect(pins.count == 1)
            #expect(pins.first?.coordinate.longitude == longitude)
        }
    }

    @Test func resolutionRecoversAfterFailureAndRediscovery() {
        var attempts: [Resolver] = []
        let browser = MeshCoreServiceBrowser {
            let resolver = Resolver()
            attempts.append(resolver)
            return resolver
        }
        let radio = [("radio", [String: String]())]
        browser.update(radio)
        attempts[0].completion?(nil)
        browser.update(radio)
        #expect(attempts.count == 2)
        browser.update([])
        #expect(attempts.last?.cancelled == true)
        browser.update(radio)
        attempts.last?.completion?(("radio.local", 5000))
        #expect(browser.companions.first?.host == "radio.local")
        browser.stop()
    }

    private final class Resolver: CompanionResolving {
        var completion: (((String, UInt16)?) -> Void)?
        var cancelled = false

        func start(name: String, type: String, completion: @escaping ((String, UInt16)?) -> Void) {
            self.completion = completion
        }

        func cancel() { cancelled = true }
    }
}
