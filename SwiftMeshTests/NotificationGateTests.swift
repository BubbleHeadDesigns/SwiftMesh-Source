//
//  NotificationGateTests.swift
//  SwiftMeshTests
//
//  Which incoming messages alert, and which overheard acknowledgements
//  count toward an emergency incident.
//

import Testing
@testable import SwiftMesh

@Suite("Notification gating")
struct NotificationGateTests {
    private let mayday = MECPReport(severity: .mayday, codes: ["M01"], freetext: "")
    private let urgent = MECPReport(severity: .urgent, codes: ["M07"], freetext: "")
    private let routine = MECPReport(severity: .routine, codes: ["B03"], freetext: "")
    private let maydayDrill = MECPReport(severity: .mayday, codes: ["D01", "M01"], freetext: "")
    private let ack = MECPReport.acknowledgement(of: ["M01"])

    @Test("All alerts for everything; Mute alerts for nothing ordinary")
    func basicLevels() {
        #expect(NotificationGate.shouldNotify(level: .all, mentioned: false, report: nil))
        #expect(!NotificationGate.shouldNotify(level: .mute, mentioned: true, report: nil))
    }

    @Test("Mentions Only alerts only when mentioned")
    func mentionsOnly() {
        #expect(NotificationGate.shouldNotify(level: .mentions, mentioned: true, report: nil))
        #expect(!NotificationGate.shouldNotify(level: .mentions, mentioned: false, report: nil))
    }

    @Test("a watched sender alerts over a muted channel")
    func watchedSenderOverridesMute() {
        #expect(NotificationGate.shouldNotify(level: .mute, mentioned: false, watchedSender: true, report: nil))
    }

    @Test("a real MAYDAY or URGENT alerts even when muted")
    func emergencyBypassesMute() {
        #expect(NotificationGate.shouldNotify(level: .mute, mentioned: false, report: mayday))
        #expect(NotificationGate.shouldNotify(level: .mute, mentioned: false, report: urgent))
    }

    @Test("drills, acknowledgements and routine reports never bypass mute")
    func nonEmergenciesRespectMute() {
        #expect(!NotificationGate.shouldNotify(level: .mute, mentioned: false, report: maydayDrill))
        #expect(!NotificationGate.shouldNotify(level: .mute, mentioned: false, report: ack))
        #expect(!NotificationGate.shouldNotify(level: .mute, mentioned: false, report: routine))
    }
}

@Suite("Incident acknowledgement matching")
struct IncidentAcknowledgementTests {
    @Test("an ack echoing all of an incident's codes counts")
    func fullEchoMatches() {
        let ack = MECPReport.acknowledgement(of: ["M01", "M07"])
        #expect(NotificationGate.acknowledgement(ack, matches: ["M01", "M07"]))
        #expect(NotificationGate.acknowledgement(ack, matches: ["m01"]))
    }

    @Test("an ack missing one of the incident's codes doesn't count")
    func partialEchoDoesNotMatch() {
        let ack = MECPReport.acknowledgement(of: ["M01"])
        #expect(!NotificationGate.acknowledgement(ack, matches: ["M01", "M07"]))
    }

    @Test("a bare R01 with no echoed codes acknowledges nothing")
    func bareAckMatchesNothing() {
        let ack = MECPReport.acknowledgement(of: [])
        #expect(!NotificationGate.acknowledgement(ack, matches: ["M01"]))
        #expect(!NotificationGate.acknowledgement(ack, matches: []))
    }
}
