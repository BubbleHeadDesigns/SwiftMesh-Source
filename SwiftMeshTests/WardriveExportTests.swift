// Modified 2026-12-20 by BubbleHead Designs for source distribution (synthetic test fixtures).
//
//  WardriveExportTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

struct WardriveExportTests {
    private let answered = WardriveSample(
        timestamp: Date(timeIntervalSince1970: 1_700_000_000),
        latitude: 12.3456736, longitude: -123.4567034, horizontalAccuracy: 8,
        nodeKeyHex: "ab12cd34", nodeType: 2,
        localSNR: 6.5, localRSSI: -98, remoteSNR: -2.25, noiseFloor: -110
    )
    private let drop = WardriveSample(
        timestamp: Date(timeIntervalSince1970: 1_700_000_060),
        latitude: 12.35, longitude: -123.46, horizontalAccuracy: 12,
        nodeKeyHex: nil, nodeType: nil,
        localSNR: nil, localRSSI: nil, remoteSNR: nil, noiseFloor: -111
    )

    @Test func bandsMatchTheCoverageMap() {
        func sample(snr: Double?) -> WardriveSample {
            WardriveSample(timestamp: .now, latitude: 0, longitude: 0, horizontalAccuracy: 5,
                           nodeKeyHex: snr == nil ? nil : "AA", nodeType: 2,
                           localSNR: snr, localRSSI: nil, remoteSNR: nil, noiseFloor: nil)
        }
        #expect(WardriveExport.band(for: sample(snr: 5)) == .strong)
        #expect(WardriveExport.band(for: sample(snr: -5)) == .workable)
        #expect(WardriveExport.band(for: sample(snr: -5.1)) == .marginal)
        #expect(WardriveExport.band(for: sample(snr: nil)) == .noAnswer)
    }

    @Test func csvHasAHeaderAndOneRowPerSample() {
        let lines = WardriveExport.csv([answered, drop]).split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(lines[0].hasPrefix("timestamp,latitude,longitude"))
        let row = lines[1].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        #expect(row.count == lines[0].split(separator: ",").count)
        #expect(row[1] == "12.345674" && row[2] == "-123.456703")
        #expect(row[4] == "yes" && row[5] == "AB12CD34" && row[6] == "repeater")
        #expect(row[11] == "strong")
        #expect(lines[2].contains(",no,,,") && lines[2].hasSuffix("no answer"))
    }

    @Test func geoJSONPutsLongitudeFirst() throws {
        let data = Data(WardriveExport.geoJSON([answered, drop]).utf8)
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(root["type"] as? String == "FeatureCollection")
        let features = try #require(root["features"] as? [[String: Any]])
        #expect(features.count == 2)
        let geometry = try #require(features[0]["geometry"] as? [String: Any])
        let coordinates = try #require(geometry["coordinates"] as? [Double])
        #expect(coordinates == [-123.4567034, 12.3456736])
        let properties = try #require(features[0]["properties"] as? [String: Any])
        #expect(properties["node_key"] as? String == "AB12CD34")
        #expect(properties["answered"] as? Bool == true)
        let dropProperties = try #require(features[1]["properties"] as? [String: Any])
        #expect(dropProperties["node_key"] == nil)
        #expect(dropProperties["band"] as? String == "no answer")
    }

    @Test func kmlIsWellFormedWithColouredStyles() throws {
        let kml = WardriveExport.kml([answered, drop])
        // XMLParser, not XMLDocument: it exists on iOS too, so the iOS
        // test target builds.
        #expect(XMLParser(data: Data(kml.utf8)).parse())
        #expect(kml.components(separatedBy: "<Placemark>").count == 3)
        #expect(kml.contains("<coordinates>-123.456703,12.345674</coordinates>"))
        #expect(kml.contains("<styleUrl>#strong</styleUrl>"))
        #expect(kml.contains("<styleUrl>#no-answer</styleUrl>"))
        // aabbggrr for the system green #34C759.
        #expect(WardriveExport.kmlColors[.strong] == "ff59c734")
    }
}
