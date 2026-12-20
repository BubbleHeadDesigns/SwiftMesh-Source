//
//  MECPReportTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

@Suite("MECPReport")
struct MECPReportTests {
    @Test("parses the documented ATAK example")
    func parsesDocumentedExample() {
        let report = MECPReport.parse("MECP/0/M01 M07 2pax 48.6520,20.1305")
        #expect(report?.severity == .mayday)
        #expect(report?.codes == ["M01", "M07"])
        #expect(report?.freetext == "2pax 48.6520,20.1305")
    }

    @Test("round-trips through encode/parse")
    func roundTrips() {
        let original = MECPReport(severity: .urgent, codes: ["M01"], freetext: "need water")
        let parsed = MECPReport.parse(original.encoded)
        #expect(parsed == original)
    }

    @Test("a report with no freetext parses with an empty freetext")
    func noFreetext() {
        let report = MECPReport.parse("MECP/3/R01")
        #expect(report?.severity == .routine)
        #expect(report?.codes == ["R01"])
        #expect(report?.freetext == "")
    }

    @Test("rejects an out-of-range severity")
    func rejectsBadSeverity() {
        #expect(MECPReport.parse("MECP/9/M01") == nil)
    }

    @Test("rejects text with no valid code token")
    func rejectsMissingCode() {
        #expect(MECPReport.parse("MECP/0/not a code") == nil)
    }

    @Test("rejects ordinary chat text")
    func rejectsOrdinaryText() {
        #expect(MECPReport.parse("hey is anyone there") == nil)
    }

    @Test("drill codes are flagged")
    func drillFlag() {
        let report = MECPReport.parse("MECP/0/D01")
        #expect(report?.isDrill == true)
    }

    @Test("known codes resolve to their documented label; unknown codes don't guess one")
    func knownAndUnknownLabels() {
        #expect(MECPCode.label(for: "M01") == "Injury")
        #expect(MECPCode.label(for: "Z99") == nil)
    }

    @Test("channel messages parse past the firmware's Name: prefix")
    func channelSenderPrefix() {
        let report = MECPReport.parse(messageText: "Ridge Team: MECP/0/M01 2pax", isChannel: true)
        #expect(report?.severity == .mayday)
        #expect(report?.codes == ["M01"])
        #expect(report?.freetext == "2pax")
    }

    @Test("a bare colon inside the sender name doesn't break parsing")
    func channelSenderPrefixWithColonInName() {
        #expect(MECPReport.parse(messageText: "Base:North: MECP/1/M07", isChannel: true)?.severity == .urgent)
    }

    @Test("acknowledgement is ROUTINE R01 echoing the report's codes")
    func acknowledgementFormat() {
        let ack = MECPReport.acknowledgement(of: ["M01", "M07"])
        #expect(ack.encoded == "MECP/3/R01 M01 M07")
        #expect(ack.isResponse)
        #expect(ack.echoedCodes == ["M01", "M07"])
    }

    @Test("an ack heard on a channel is a response, never a new MAYDAY")
    func ackIsNotAnEmergency() throws {
        let heard = try #require(MECPReport.parse(messageText: "Base: MECP/0/R01 M01", isChannel: true))
        #expect(heard.isResponse)
        #expect(!heard.isDrill)
    }

    @Test("only R codes and the documented beacon replies count as responses")
    func responseCodes() {
        #expect(MECPCode.isResponse("R01"))
        #expect(MECPCode.isResponse("r02"))
        #expect(MECPCode.isResponse("B02"))
        #expect(MECPCode.isResponse("B03"))
        // A distress beacon itself must never be mistaken for a reply.
        #expect(!MECPCode.isResponse("B01"))
        #expect(!MECPCode.isResponse("M01"))
    }

    @Test("channel sender label is the text before the first \": \"")
    func channelSenderLabel() {
        #expect(MECPReport.channelSenderLabel(in: "Ridge Team: MECP/0/M01") == "Ridge Team")
        #expect(MECPReport.channelSenderLabel(in: "MECP/0/M01 note: x") == nil)
        #expect(MECPReport.channelSenderLabel(in: "no separator") == nil)
    }

    @Test("direct and room messages don't strip a prefix")
    func nonChannelDoesNotStripPrefix() {
        #expect(MECPReport.parse(messageText: "fwd: MECP/0/M01", isChannel: false) == nil)
        #expect(MECPReport.parse(messageText: "MECP/0/M01", isChannel: false)?.severity == .mayday)
    }
}

extension MECPReportTests {
    @Test("Watch background handoff excludes reports, drills and replies but allows chat")
    func watchQueue() {
        for text in ["MECP/0/M01", " MECP/1/D01 M07 ", "MECP/2/R01 M01", "MECP/0/B03"] {
            #expect(!MECPReport.canQueueFromWatch(text))
        }
        #expect(MECPReport.canQueueFromWatch("Meet at the office"))
    }

    @Test("Watch SOS only includes recent accurate fixes")
    func watchLocation() {
        let now = Date.now
        #expect(MECPReport.usableWatchFix(timestamp: now.addingTimeInterval(-60), accuracy: 100, now: now))
        for offset in [-61.0, 1.0] {
            #expect(!MECPReport.usableWatchFix(timestamp: now.addingTimeInterval(offset), accuracy: 1, now: now))
        }
        for accuracy in [-1.0, 101, .nan, .infinity] {
            #expect(!MECPReport.usableWatchFix(timestamp: now, accuracy: accuracy, now: now))
        }
    }
}
