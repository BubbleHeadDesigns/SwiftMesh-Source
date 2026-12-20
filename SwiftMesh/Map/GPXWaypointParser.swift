//
//  GPXWaypointParser.swift
//  SwiftMesh
//

import Foundation

struct GPXWaypoint: Sendable {
    let name: String
    let type: String
    let latitude: Double
    let longitude: Double
}

struct GPXTrackPoint: Sendable {
    let latitude: Double
    let longitude: Double
    let recordedAt: Date?
}

struct GPXImport: Sendable {
    let waypoints: [GPXWaypoint]
    let trackPoints: [GPXTrackPoint]
}

enum GPXWaypointParser: Error {
    case invalidDocument

    static func parse(_ data: Data) throws -> [GPXWaypoint] {
        try parseDocument(data).waypoints
    }

    static func parseDocument(_ data: Data) throws -> GPXImport {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else { throw parser.parserError ?? invalidDocument }
        return GPXImport(waypoints: delegate.waypoints, trackPoints: delegate.trackPoints)
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var waypoints: [GPXWaypoint] = []
        var trackPoints: [GPXTrackPoint] = []
        private var latitude: Double?
        private var longitude: Double?
        private var name = ""
        private var type = ""
        private var time = ""
        private var activeElement = ""
        private var coordinateElement: String?

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            activeElement = elementName
            guard elementName == "wpt" || elementName == "trkpt" else { return }
            latitude = attributeDict["lat"].flatMap(Double.init)
            longitude = attributeDict["lon"].flatMap(Double.init)
            name = ""
            type = ""
            time = ""
            coordinateElement = elementName
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            switch activeElement {
            case "name": name += string
            case "type": type += string
            case "time": time += string
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            defer { activeElement = "" }
            guard (elementName == "wpt" || elementName == "trkpt"), coordinateElement == elementName,
                  let latitude, let longitude,
                  (-90...90).contains(latitude), (-180...180).contains(longitude) else { return }
            if elementName == "wpt" {
                let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedType = type.trimmingCharacters(in: .whitespacesAndNewlines)
                waypoints.append(GPXWaypoint(name: trimmedName.isEmpty ? "Imported Waypoint" : trimmedName, type: trimmedType.isEmpty ? "Waypoint" : trimmedType, latitude: latitude, longitude: longitude))
            } else {
                let timestamp = GPXWaypointParser.parseGPXTime(time.trimmingCharacters(in: .whitespacesAndNewlines))
                trackPoints.append(GPXTrackPoint(latitude: latitude, longitude: longitude, recordedAt: timestamp))
            }
            coordinateElement = nil
        }
    }

    /// GPX times are ISO 8601, often with fractional seconds
    /// ("2024-05-01T12:00:00.123Z"), which the default formatter rejects.
    static func parseGPXTime(_ text: String) -> Date? {
        guard !text.isEmpty else { return nil }
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}

/// GPX 1.1 uses decimal coordinates, never scientific notation. Longitude
/// excludes +180, which is the same meridian as -180.
enum GPXWriter {
    static func document(waypoints: [GPXWaypoint], track: [GPXTrackPoint]) -> String {
        var lines = [#"<?xml version="1.0" encoding="UTF-8"?>"#,
                     #"<gpx version="1.1" creator="SwiftMesh" xmlns="http://www.topografix.com/GPX/1/1">"#]
        for point in waypoints {
            guard let pair = coordinates(point.latitude, point.longitude) else { continue }
            lines.append("  <wpt \(pair)><name>\(escape(point.name))</name><type>\(escape(point.type))</type></wpt>")
        }
        var opened = false
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for point in track {
            guard let pair = coordinates(point.latitude, point.longitude) else { continue }
            if !opened {
                lines.append("  <trk><name>SwiftMesh Local Track</name><trkseg>")
                opened = true
            }
            let time = point.recordedAt.map { "<time>\(formatter.string(from: $0))</time>" } ?? ""
            lines.append("    <trkpt \(pair)>\(time)</trkpt>")
        }
        if opened { lines.append("  </trkseg></trk>") }
        lines.append("</gpx>")
        return lines.joined(separator: "\n")
    }

    private static func coordinates(_ lat: Double, _ lon: Double) -> String? {
        guard (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        let longitude = String(format: "%.9f", lon)
        let x = longitude == "180.000000000" ? "-180.000000000" : longitude
        return "lat=\"\(String(format: "%.9f", lat))\" lon=\"\(x)\""
    }

    private static func escape(_ text: String) -> String {
        let scalars = text.unicodeScalars.filter {
            switch $0.value {
            case 9, 10, 13, 32...0xd7ff, 0xe000...0xfffd, 0x10000...0x10ffff: true
            default: false
            }
        }
        return String(scalars).replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
