// Modified 2026-12-20 by BubbleHead Designs for source distribution (synthetic coordinate and node prefix).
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
        #expect(lines[2].contains(",no,,,") && lines[2].hasSuffix("no answer,,"))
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

extension WardriveExportTests {
    @Test func previousSaveRecoveryAndClear() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WardriveStore(deviceProfileID: "a", directory: dir)
        let other = WardriveStore(deviceProfileID: "b", directory: dir)
        #expect(try store.load().samples.isEmpty)
        try store.save([answered])
        try store.save([answered, drop])
        try other.save([drop])
        #expect(try store.load().samples == [answered, drop])
        try Data("damaged".utf8).write(to: store.url())
        let fallback = try store.load()
        #expect(fallback.recovered)
        #expect(fallback.samples == [answered])
        #expect(throws: (any Error).self) { try store.save([drop]) }
        #expect(try store.restorePrevious() == [answered])
        #expect(try !store.load().recovered)
        try store.save([answered, drop])
        try store.clear()
        #expect(try store.load().samples.isEmpty)
        try Data("damaged".utf8).write(to: store.url())
        #expect(throws: (any Error).self) { try store.load() }
        #expect(try other.load().samples == [drop])
    }

    @Test func sessionsCountScansNotResponders() throws {
        let session = UUID()
        var first = answered
        first.surveyID = session
        first.scanID = UUID()
        var second = first
        second.id = UUID()
        var missed = drop
        missed.surveyID = session
        missed.scanID = UUID()
        let history = WardriveSurvey.summaries([first, second, missed, answered])
        #expect(history.count == 2)
        let survey = try #require(history.first { $0.id == session })
        #expect(survey.scans == 2)
        #expect(survey.drops == 1)
        #expect(survey.responders == 1)
        #expect(history.first { $0.id == nil }?.scans == nil)
        #expect(WardriveExport.csv([first]).contains(session.uuidString))
        #expect(WardriveExport.geoJSON([first]).contains(session.uuidString))
    }

    @Test func legacyHistoryWithoutGroupingKeys() throws {
        let data = try JSONEncoder().encode([answered])
        #expect(!String(decoding: data, as: UTF8.self).contains("surveyID"))
        let restored = try JSONDecoder().decode([WardriveSample].self, from: data)
        #expect(restored == [answered])
        #expect(WardriveSurvey.summaries(restored).first?.scans == nil)
    }

    @Test func invalidSampleCannotEraseValidExport() throws {
        let bad = WardriveSample(timestamp: .now, latitude: .infinity, longitude: 0, horizontalAccuracy: 1,
                                 nodeKeyHex: nil, nodeType: nil, localSNR: .nan, localRSSI: nil,
                                 remoteSNR: nil, noiseFloor: nil)
        for format in WardriveExportFormat.allCases {
            #expect(WardriveExport.render([bad, answered], as: format) == WardriveExport.render([answered], as: format))
        }
        #expect(!WardriveExport.kml([answered]).contains("<href>"))
        let text = WardriveExport.render([answered, drop], as: .gpx)
        let points = try GPXWaypointParser.parseDocument(Data(text.utf8)).trackPoints
        #expect(points.count == 2)
        #expect(points.first?.recordedAt == answered.timestamp)
        #expect(points.first?.longitude == answered.longitude)
        #expect(WardriveExportFile(samples: [answered], format: .csv).fileName != WardriveExportFile(samples: [drop], format: .csv).fileName)
    }
}
