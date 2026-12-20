//
//  CoTEventTests.swift
//  SwiftMeshTests
//

import Testing
import SwiftData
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

extension CoTEventTests {
    @Test("TAK endpoints accept bare addresses and exclude URLs and embedded credentials")
    func gatewayHosts() {
        for host in ["239.2.3.1", "test.example.", "tak-1.local", "::1", "2001:db8::2"] {
            #expect(TAKGatewaySettingsStore.validHost(host))
        }
        for host in ["", "bad host", "a..b", "name@host", "name:secret@host", "https://host",
                     "host:8087", "host/path", "host?key=value", "host#token", "host\n"] {
            #expect(!TAKGatewaySettingsStore.validHost(host))
        }
    }

    @MainActor
    @Test("TAK markers and incident positions use the older clock and expire at 24 hours")
    func positionAge() {
        let now = Date.now
        let recent = now.addingTimeInterval(-60)
        let contact = PersistedContact(
            id: "fixture", deviceProfileID: "fixture", publicKeyHex: "abcd", typeRawValue: 1,
            flagsRawValue: 0, advertisedName: "Test", lastAdvertisement: now.addingTimeInterval(60),
            lastModified: recent, latitude: 0, longitude: 12, outPathLength: 0, outPathHex: "")
        #expect(TAKGatewayService.positionTime(for: contact, now: now) == recent)
        contact.lastModified = now.addingTimeInterval(60)
        #expect(TAKGatewayService.positionTime(for: contact, now: now) == nil)
        contact.lastModified = now
        contact.lastAdvertisement = now.addingTimeInterval(-86400)
        #expect(TAKGatewayService.positionTime(for: contact, now: now) == nil)
        contact.lastAdvertisement = recent
        contact.isBlocked = true
        #expect(TAKGatewayService.positionTime(for: contact, now: now) == nil)
        contact.isBlocked = false
        for (lat, lon) in [(0.0, 0.0), (91, 1), (1, -181), (.nan, 2)] {
            contact.latitude = lat
            contact.longitude = lon
            #expect(TAKGatewayService.positionTime(for: contact, now: now) == nil)
        }
    }
}

extension CoTEventTests {
    @Test("Synthetic TAK incident suppresses drills and matches a fresh position only on its profile")
    @MainActor
    func incidentRelay() throws {
        let store = try ModelContainer(for: PersistedContact.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = store.mainContext
        let incident = MECPIncident(id: "local-id", deviceProfileID: "a", threadID: "dm", senderKey: "ab",
                                    senderDisplayName: "Fixture", severityRawValue: 0, codesText: "D01 M01", freetext: "")
        func event() -> String? { TAKGatewayService.incidentXML(for: incident, in: context) }
        #expect(event() == nil)
        incident.isResolved = true
        #expect(event() == nil)
        incident.isResolved = false
        incident.codesText = "R01 M01"
        #expect(event() == nil)
        incident.codesText = "M01"
        let contact = PersistedContact(
            id: "one", deviceProfileID: "b", publicKeyHex: "abcd", typeRawValue: 1,
            flagsRawValue: 0, advertisedName: "Test", lastAdvertisement: .now,
            lastModified: .now, latitude: 48, longitude: 12, outPathLength: 0, outPathHex: "")
        context.insert(contact)
        try context.save()
        #expect(try #require(event()).contains(#"lat="0.0000000""#))
        contact.deviceProfileID = "a"
        try context.save()
        let alert = try #require(event())
        #expect(alert.contains(#"lat="48.0000000""#))
        #expect(alert.contains(#"alert="true""#))
        #expect(!alert.contains("local-id"))
        contact.isBlocked = true
        #expect(try #require(event()).contains(#"lat="0.0000000""#))
        contact.isBlocked = false
        contact.lastAdvertisement = .now.addingTimeInterval(-90000)
        incident.isResolved = true
        let cancel = try #require(event())
        #expect(cancel.contains(#"alert="false""#))
        #expect(cancel.contains(#"lat="0.0000000""#))
        let uid = try #require(alert.components(separatedBy: "uid=\"").dropFirst().first?.split(separator: "\"").first)
        #expect(cancel.contains("uid=\"\(uid)\""))
    }
}
