//
//  ChatDetailViewLeadingCallsignTests.swift
//  SwiftMeshTests
//
//  Regression coverage for ChatDetailView.leadingCallsign — the best-effort
//  fallback tap-to-tag uses on channel messages, since ChannelMessage
//  carries no sender field at all and the "Callsign: text" look of real
//  channel traffic is purely a community convention parsed back out of
//  the message body.
//

import Testing
@testable import SwiftMesh

@Suite("ChatDetailView.leadingCallsign")
@MainActor
struct ChatDetailViewLeadingCallsignTests {
    @Test("plain callsign prefix is extracted")
    func plainCallsignExtracted() {
        #expect(ChatDetailView.leadingCallsign(in: "KF4VE: Hey there mesh, am I getting out today?") == "KF4VE")
    }

    @Test("multi-word callsigns/handles seen live are extracted, not rejected for containing spaces")
    func multiWordHandlesExtracted() {
        #expect(ChatDetailView.leadingCallsign(in: "CS GA: Hello") == "CS GA")
        #expect(ChatDetailView.leadingCallsign(in: "Woody Actual V4: Morning everyone!") == "Woody Actual V4")
        #expect(ChatDetailView.leadingCallsign(in: "N4RET - Pres: Hello from N. Johnson City, TN.") == "N4RET - Pres")
    }

    @Test("a message with no colon at all has no callsign")
    func noColonIsNil() {
        #expect(ChatDetailView.leadingCallsign(in: "just a plain message") == nil)
    }

    @Test("a leading clock time isn't mistaken for a callsign")
    func clockTimeIsRejected() {
        #expect(ChatDetailView.leadingCallsign(in: "11:30 meet at the ridge") == nil)
    }

    @Test("an implausibly long label before the colon is rejected")
    func overlongLabelIsRejected() {
        let longLabel = String(repeating: "x", count: 40)
        #expect(ChatDetailView.leadingCallsign(in: "\(longLabel): hello") == nil)
    }

    @Test("surrounding whitespace around the label is trimmed")
    func whitespaceIsTrimmed() {
        #expect(ChatDetailView.leadingCallsign(in: "  KF4VE  : Hey there") == "KF4VE")
    }
}
