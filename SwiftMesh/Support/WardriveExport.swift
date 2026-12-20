//
//  WardriveExport.swift
//  SwiftMesh
//
//  Wardrive samples as files for other tools: CSV (spreadsheets, Google My
//  Maps), GeoJSON (QGIS, geojson.io, Felt) and KML (Google Earth). Points
//  in KML are coloured the same way as the in-app coverage map (see
//  TraceRoute.color(forSNR:)): green at 5 dB SNR or better, yellow from
//  -5 dB, red below that, grey when nothing answered.
//

import Foundation
import CoreTransferable
import UniformTypeIdentifiers

enum WardriveExportFormat: String, CaseIterable, Identifiable, Sendable {
    case csv, geoJSON, kml, gpx

    var id: String { rawValue }

    var label: String {
        switch self {
        case .csv: "CSV"
        case .geoJSON: "GeoJSON"
        case .kml: "KML (Google Earth)"
        case .gpx: "GPX"
        }
    }

    var fileExtension: String {
        switch self {
        case .csv: "csv"
        case .geoJSON: "geojson"
        case .kml: "kml"
        case .gpx: "gpx"
        }
    }

    var contentType: UTType {
        switch self {
        case .csv: .commaSeparatedText
        case .geoJSON: UTType(filenameExtension: "geojson") ?? .json
        case .gpx: UTType(filenameExtension: "gpx") ?? .xml
        case .kml: UTType(filenameExtension: "kml") ?? .xml
        }
    }
}

enum WardriveExport {
    /// Signal band for a sample, matching the coverage map's colours.
    enum Band: String {
        case strong, workable, marginal, noAnswer = "no answer"
    }

    static func band(for sample: WardriveSample) -> Band {
        guard !sample.isDrop, let snr = sample.localSNR else { return .noAnswer }
        switch snr {
        case 5...: return .strong
        case -5..<5: return .workable
        default: return .marginal
        }
    }

    static func render(_ samples: [WardriveSample], as format: WardriveExportFormat) -> String {
        switch format {
        case .csv: csv(samples)
        case .geoJSON: geoJSON(samples)
        case .kml: kml(samples)
        case .gpx:
            GPXWriter.document(waypoints: [], track: samples.filter(\.isValidSurveyPoint).map {
                GPXTrackPoint(latitude: $0.latitude, longitude: $0.longitude, recordedAt: $0.timestamp)
            })
        }
    }

    private static let timestampFormat = Date.ISO8601FormatStyle()

    private static func nodeTypeName(_ type: UInt8?) -> String {
        switch type {
        case 2: "repeater"
        case 3: "room"
        case nil: ""
        default: "other"
        }
    }

    // MARK: CSV

    static func csv(_ samples: [WardriveSample]) -> String {
        var lines = ["timestamp,latitude,longitude,accuracy_m,answered,node_key,node_type,local_snr,local_rssi,remote_snr,noise_floor,band,survey_id,scan_id"]
        for sample in samples where sample.isValidSurveyPoint {
            let fields: [String] = [
                sample.timestamp.formatted(timestampFormat),
                String(format: "%.6f", sample.latitude),
                String(format: "%.6f", sample.longitude),
                String(format: "%.0f", sample.horizontalAccuracy),
                sample.isDrop ? "no" : "yes",
                sample.nodeKeyHex?.uppercased() ?? "",
                nodeTypeName(sample.nodeType),
                sample.localSNR.map { String(format: "%.2f", $0) } ?? "",
                sample.localRSSI.map(String.init) ?? "",
                sample.remoteSNR.map { String(format: "%.2f", $0) } ?? "",
                sample.noiseFloor.map(String.init) ?? "",
                band(for: sample).rawValue,
                sample.surveyID?.uuidString ?? "", sample.scanID?.uuidString ?? ""
            ]
            // Every field is a number, hex, ISO date or a fixed word, so no
            // value can contain a comma, quote or newline needing escapes.
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: GeoJSON

    static func geoJSON(_ samples: [WardriveSample]) -> String {
        let features: [[String: Any]] = samples.filter(\.isValidSurveyPoint).map { sample in
            var properties: [String: Any] = [
                "timestamp": sample.timestamp.formatted(timestampFormat),
                "accuracy_m": sample.horizontalAccuracy,
                "answered": !sample.isDrop,
                "band": band(for: sample).rawValue
            ]
            if let survey = sample.surveyID { properties["survey_id"] = survey.uuidString }
            if let scan = sample.scanID { properties["scan_id"] = scan.uuidString }
            if let key = sample.nodeKeyHex { properties["node_key"] = key.uppercased() }
            if sample.nodeType != nil { properties["node_type"] = nodeTypeName(sample.nodeType) }
            if let value = sample.localSNR { properties["local_snr"] = value }
            if let value = sample.localRSSI { properties["local_rssi"] = value }
            if let value = sample.remoteSNR { properties["remote_snr"] = value }
            if let value = sample.noiseFloor { properties["noise_floor"] = value }
            return [
                "type": "Feature",
                // GeoJSON is longitude first.
                "geometry": ["type": "Point", "coordinates": [sample.longitude, sample.latitude]],
                "properties": properties
            ]
        }
        let collection: [String: Any] = ["type": "FeatureCollection", "features": features]
        guard let data = try? JSONSerialization.data(withJSONObject: collection, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return #"{"type":"FeatureCollection","features":[]}"#
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: KML

    /// KML colours are aabbggrr: the system green, yellow, red and grey
    /// (#34C759, #FFCC00, #FF3B30, #8E8E93) written blue-green-red.
    static let kmlColors: [Band: String] = [
        .strong: "ff59c734",
        .workable: "ff00ccff",
        .marginal: "ff303bff",
        .noAnswer: "ff938e8e"
    ]

    static func kml(_ samples: [WardriveSample]) -> String {
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <kml xmlns="http://www.opengis.net/kml/2.2">
        <Document>
        <name>SwiftMesh wardrive</name>

        """
        for band in [Band.strong, .workable, .marginal, .noAnswer] {
            out += """
            <Style id="\(styleID(band))"><IconStyle><color>\(kmlColors[band] ?? "ffffffff")</color><scale>0.6</scale>\
            </IconStyle></Style>

            """
        }
        for sample in samples where sample.isValidSurveyPoint {
            let band = band(for: sample)
            let name = sample.nodeKeyHex.map { String($0.uppercased().prefix(2)) } ?? "No answer"
            var details = [band.rawValue.capitalized]
            if let snr = sample.localSNR { details.append(String(format: "SNR %.1f dB", snr)) }
            if let rssi = sample.localRSSI { details.append("RSSI \(rssi) dBm") }
            if let remote = sample.remoteSNR { details.append(String(format: "they heard us at %.1f dB", remote)) }
            out += """
            <Placemark><name>\(name)</name><description>\(escape(details.joined(separator: ", ")))</description>\
            <TimeStamp><when>\(sample.timestamp.formatted(timestampFormat))</when></TimeStamp>\
            <styleUrl>#\(styleID(band))</styleUrl>\
            <Point><coordinates>\(String(format: "%.6f,%.6f", sample.longitude, sample.latitude))</coordinates></Point></Placemark>

            """
        }
        out += "</Document>\n</kml>\n"
        return out
    }

    private static func styleID(_ band: Band) -> String {
        band.rawValue.replacingOccurrences(of: " ", with: "-")
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// A wardrive export handed to the share sheet; the file is written only
/// when the user actually picks a destination.
struct WardriveExportFile: Transferable {
    let samples: [WardriveSample]
    let format: WardriveExportFormat
    private let exportID = UUID()

    var fileName: String {
        let day = Date.now.formatted(.iso8601.year().month().day())
        return "SwiftMesh-wardrive-\(day)-\(exportID).\(format.fileExtension)"
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { try $0.write() }
            .exportingCondition { $0.format == .csv }
        FileRepresentation(exportedContentType: WardriveExportFormat.geoJSON.contentType) { try $0.write() }
            .exportingCondition { $0.format == .geoJSON }
        FileRepresentation(exportedContentType: WardriveExportFormat.gpx.contentType) { try $0.write() }
            .exportingCondition { $0.format == .gpx }
        FileRepresentation(exportedContentType: WardriveExportFormat.kml.contentType) { try $0.write() }
            .exportingCondition { $0.format == .kml }
    }

    private func write() throws -> SentTransferredFile {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try WardriveExport.render(samples, as: format).write(to: url, atomically: true, encoding: .utf8)
        return SentTransferredFile(url)
    }
}
