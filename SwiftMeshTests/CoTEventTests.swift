//
//  CoTEventTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

@Suite("CoTEvent")
struct CoTEventTests {
    @Test("position report carries the given uid, callsign, and fixed-precision coordinates")
    func positionReportFields() {
        let xml = CoTEvent.positionReport(uid: "SwiftMesh-abc123", callsign: "Alice", latitude: 48.652, longitude: 20.1305)
        #expect(xml.contains(#"uid="SwiftMesh-abc123""#))
        #expect(xml.contains(#"callsign="Alice""#))
        #expect(xml.contains(#"lat="48.6520000""#))
        #expect(xml.contains(#"lon="20.1305000""#))
        #expect(xml.contains(#"type="a-f-G-U-C""#))
    }

    @Test("coordinates near zero never use scientific notation")
    func noScientificNotation() {
        #expect(CoTEvent.formatCoordinate(0.00001) == "0.0000100")
        #expect(CoTEvent.formatCoordinate(-0.00001) == "-0.0000100")
        let xml = CoTEvent.positionReport(uid: "u", callsign: "c", latitude: 0.00001, longitude: -0.00002)
        #expect(!xml.contains("e-"))
    }

    @Test("position report uses last-heard time as start and the given stale time")
    func positionReportLastHeard() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-04T12:00:00Z"))
        let heard = now.addingTimeInterval(-3600)
        let xml = CoTEvent.positionReport(
            uid: "u", callsign: "c", latitude: 1, longitude: 2,
            lastHeard: heard, staleAt: heard.addingTimeInterval(86_400), now: now
        )
        #expect(xml.contains(#"time="2026-11-04T12:00:00.000Z""#))
        #expect(xml.contains(#"start="2026-11-04T11:00:00.000Z""#))
        #expect(xml.contains(#"stale="2026-11-05T11:00:00.000Z""#))
        #expect(xml.contains("Last heard on mesh"))
    }

    @Test("position report has no emergency detail")
    func positionReportHasNoEmergency() {
        let xml = CoTEvent.positionReport(uid: "u", callsign: "c", latitude: 0, longitude: 0)
        #expect(!xml.contains("<emergency"))
    }

    @Test("emergency alert sets alert=true, carries severity and codes in remarks")
    func emergencyAlertFields() {
        let xml = CoTEvent.emergencyAlert(
            uid: "SwiftMesh-mecp-1", callsign: "Bob", severityLabel: "MAYDAY", codesText: "M01 M07",
            freetext: "2pax", latitude: 48.0, longitude: 20.0
        )
        #expect(xml.contains(#"uid="SwiftMesh-mecp-1""#))
        #expect(xml.contains(#"<emergency alert="true" type="911 Alert">"#))
        #expect(xml.contains("MAYDAY: M01 M07 (2pax)"))
        #expect(xml.contains(#"lat="48.0000000""#))
        #expect(!xml.contains("position unknown"))
        #expect(!xml.contains("—"))
    }

    @Test("emergency alert with unknown position falls back to 0/0 and says so")
    func emergencyAlertUnknownPosition() {
        let xml = CoTEvent.emergencyAlert(
            uid: "u", callsign: "c", severityLabel: "URGENT", codesText: "M01", freetext: "",
            latitude: nil, longitude: nil
        )
        #expect(xml.contains(#"lat="0.0000000""#))
        #expect(xml.contains(#"lon="0.0000000""#))
        #expect(xml.contains("[position unknown]"))
    }

    @Test("cancel keeps the alert's uid, callsign, and position, and sets alert=false")
    func cancelMatchesAlert() {
        let xml = CoTEvent.emergencyCancel(uid: "SwiftMesh-mecp-1", callsign: "Bob", latitude: 48.0, longitude: 20.0)
        #expect(xml.contains(#"uid="SwiftMesh-mecp-1""#))
        #expect(xml.contains(#"callsign="Bob""#))
        #expect(xml.contains(#"lat="48.0000000""#))
        #expect(xml.contains(#"<emergency alert="false" type="Cancel"/>"#))
    }

    @Test("callsign and freetext are XML-escaped against injection")
    func xmlEscaping() {
        let xml = CoTEvent.positionReport(uid: "u", callsign: "<evil attr=\"x\">&", latitude: 0, longitude: 0)
        #expect(!xml.contains("<evil"))
        #expect(xml.contains("&lt;evil"))
        #expect(xml.contains("&amp;"))

        let alert = CoTEvent.emergencyAlert(
            uid: "u", callsign: "c", severityLabel: "MAYDAY", codesText: "M01",
            freetext: "</emergency><x>", latitude: nil, longitude: nil
        )
        #expect(!alert.contains("</emergency><x>"))
    }

    @Test("control characters XML can't carry are stripped")
    func controlCharactersStripped() {
        let xml = CoTEvent.positionReport(uid: "u", callsign: "Bad\u{0}\u{7}Name\u{1F}", latitude: 0, longitude: 0)
        #expect(xml.contains(#"callsign="BadName""#))
        #expect(!xml.unicodeScalars.contains { $0.value < 0x20 && ![0x09, 0x0A, 0x0D].contains($0.value) })
    }

    @Test("a re-sent alert keeps its original start time")
    func alertStartIsFirstHeard() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-04T12:00:00Z"))
        let xml = CoTEvent.emergencyAlert(
            uid: "u", callsign: "c", severityLabel: "MAYDAY", codesText: "M01", freetext: "",
            latitude: nil, longitude: nil, firstHeard: now.addingTimeInterval(-1800), now: now
        )
        #expect(xml.contains(#"start="2026-11-04T11:30:00.000Z""#))
        #expect(xml.contains(#"time="2026-11-04T12:00:00.000Z""#))
    }

    @Test("every event is a single event element with a point and detail")
    func structuralShape() {
        let xml = CoTEvent.positionReport(uid: "u", callsign: "c", latitude: 1, longitude: 2)
        #expect(xml.contains("<event "))
        #expect(xml.contains("<point "))
        #expect(xml.contains("<detail>"))
        #expect(xml.contains("</detail>"))
        #expect(xml.contains("</event>"))
    }
}
