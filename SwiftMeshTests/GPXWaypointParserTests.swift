import Foundation
import CoreLocation
import Testing
@testable import SwiftMesh

@Suite("GPX waypoint parser")
struct GPXWaypointParserTests {
    @Test("parses named GPX waypoints")
    func parsesWaypoints() throws {
        let document = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1"><wpt lat="38.8977" lon="-77.0365"><name>Field Base</name><type>Repeater</type></wpt></gpx>
        """

        let waypoints = try GPXWaypointParser.parse(Data(document.utf8))

        #expect(waypoints.count == 1)
        #expect(waypoints[0].name == "Field Base")
        #expect(waypoints[0].type == "Repeater")
        #expect(waypoints[0].latitude == 38.8977)
        #expect(waypoints[0].longitude == -77.0365)
    }

    @Test("ignores out-of-range coordinates")
    func ignoresInvalidCoordinates() throws {
        let document = "<gpx version=\"1.1\"><wpt lat=\"95\" lon=\"0\"><name>Invalid</name></wpt></gpx>"
        #expect(try GPXWaypointParser.parse(Data(document.utf8)).isEmpty)
    }

    @Test("parses waypoints and timestamped track points together")
    func parsesMixedDocument() throws {
        let document = """
        <gpx version="1.1">
          <wpt lat="38.8977" lon="-77.0365"><name>Field Base</name></wpt>
          <trk><name>Patrol</name><trkseg>
            <trkpt lat="38.8980" lon="-77.0370"><time>2026-09-12T15:30:00Z</time></trkpt>
          </trkseg></trk>
        </gpx>
        """

        let imported = try GPXWaypointParser.parseDocument(Data(document.utf8))

        #expect(imported.waypoints.count == 1)
        #expect(imported.trackPoints.count == 1)
        #expect(imported.trackPoints[0].latitude == 38.8980)
        #expect(imported.trackPoints[0].longitude == -77.0370)
        #expect(imported.trackPoints[0].recordedAt != nil)
    }

    @Test("track point times with fractional seconds keep their real time")
    func parsesFractionalSeconds() throws {
        let document = """
        <gpx version="1.1"><trk><trkseg>
          <trkpt lat="38.8980" lon="-77.0370"><time>2026-09-12T15:30:00.250Z</time></trkpt>
        </trkseg></trk></gpx>
        """
        let imported = try GPXWaypointParser.parseDocument(Data(document.utf8))
        let expected = try #require(GPXWaypointParser.parseGPXTime("2026-09-12T15:30:00Z"))
        let recorded = try #require(imported.trackPoints.first?.recordedAt)
        #expect(abs(recorded.timeIntervalSince(expected) - 0.25) < 0.001)
    }
}

@Suite("MGRS formatter")
struct MGRSFormatterTests {
    @Test("formats the UTM central meridian at the equator")
    func formatsEquatorialCentralMeridian() {
        let coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 3)

        #expect(MGRSFormatter.coordinateString(for: coordinate) == "31NEA0000000000")
    }

    @Test("omits polar coordinates outside MGRS UTM bands")
    func omitsPolarCoordinates() {
        #expect(MGRSFormatter.coordinateString(for: CLLocationCoordinate2D(latitude: 85, longitude: 0)) == nil)
    }
}
