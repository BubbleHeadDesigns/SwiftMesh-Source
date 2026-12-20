//
//  MECPReport.swift
//  SwiftMesh
//
//  MECP (Mesh Emergency Communication Protocol, https://mecp.radio/) is a
//  plain-text emergency-report convention sent as an ordinary chat/DM
//  message: `MECP/<severity>/<codes> [freetext]`. It needs no firmware or
//  wire-protocol support — any client that can send/receive mesh text can
//  participate. Implemented from mesh-client's own operator documentation
//  (docs/emcomm.md in their repo), the one place this was independently
//  checked against: mecp.radio itself is unreachable from this
//  environment's network policy. Everything here is a clean-room
//  implementation of the documented text format, not code ported from
//  mesh-client.
//

import Foundation

enum MECPSeverity: Int, CaseIterable, Comparable {
    case mayday = 0
    case urgent = 1
    case safety = 2
    case routine = 3

    var label: String {
        switch self {
        case .mayday: "MAYDAY"
        case .urgent: "URGENT"
        case .safety: "SAFETY"
        case .routine: "ROUTINE"
        }
    }

    /// MAYDAY/URGENT alerts are documented as bypassing mute entirely —
    /// everything else respects the conversation's normal mute setting.
    var bypassesMute: Bool { self == .mayday || self == .urgent }

    static func < (lhs: MECPSeverity, rhs: MECPSeverity) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Only the codes explicitly documented in mesh-client's own operator guide
/// (the ATAK rendering example, and the Acknowledge/Confirm/Cancel-beacon
/// table) get a label here — anything else displays as its raw code text
/// rather than a guessed-at meaning, same "don't label what you don't
/// actually know" discipline the rest of SwiftMesh's diagnostics follows.
enum MECPCode {
    private static let knownLabels: [String: String] = [
        "M01": "Injury",
        "M07": "Fracture / immobile",
        "D01": "Drill",
        "D02": "Drill",
        "R01": "Acknowledged",
        "B02": "Reduce beacon rate",
        "B03": "I am OK"
    ]

    static func label(for code: String) -> String? {
        knownLabels[code.uppercased()]
    }

    static func isDrill(_ code: String) -> Bool {
        code.uppercased().hasPrefix("D")
    }

    /// `R` codes (acknowledgements/responses) and the two documented beacon
    /// replies (B02 "reduce beacon rate", B03 "I am OK") answer a report;
    /// they're never a new emergency. mesh-client's Acknowledge sends `R01`
    /// echoing the report's codes, so the echoed M/D codes must not be read
    /// as a fresh MAYDAY by receivers. Other B codes are deliberately NOT
    /// included: a distress beacon itself is a B-series report, and
    /// misreading one as a reply would silence a real emergency.
    static func isResponse(_ code: String) -> Bool {
        let upper = code.uppercased()
        return upper.hasPrefix("R") || upper == "B02" || upper == "B03"
    }
}

struct MECPReport: Equatable {
    let severity: MECPSeverity
    let codes: [String]
    let freetext: String

    /// A delayed handoff can replay a resolved emergency or an obsolete reply.
    static func canQueueFromWatch(_ text: String) -> Bool {
        parse(text.trimmingCharacters(in: .whitespacesAndNewlines)) == nil
    }

    static func usableWatchFix(timestamp: Date, accuracy: Double, now: Date = .now) -> Bool {
        (0...60).contains(now.timeIntervalSince(timestamp)) && (0...100).contains(accuracy)
    }

    var isDrill: Bool { codes.contains { MECPCode.isDrill($0) } }

    /// A reply to another report (an acknowledgement or beacon control),
    /// not a new incident. See MECPCode.isResponse.
    var isResponse: Bool { codes.contains { MECPCode.isResponse($0) } }

    /// The codes a response echoes back, i.e. its codes minus the
    /// response codes themselves: `R01 M01 M07` echoes `M01 M07`.
    var echoedCodes: [String] { codes.filter { !MECPCode.isResponse($0) } }

    /// The acknowledgement mesh-client documents: `R01` echoing the
    /// report's codes. Sent at ROUTINE, where mesh-client's response
    /// workflow starts, so even a receiver that doesn't recognize `R01`
    /// never treats an ack as a MAYDAY/URGENT (no mute bypass, no TAK 911).
    static func acknowledgement(of codes: [String]) -> MECPReport {
        MECPReport(severity: .routine, codes: ["R01"] + codes.filter { !MECPCode.isResponse($0) }, freetext: "")
    }

    /// The firmware's `Name: ` label on a received channel message, when
    /// the text carries one in front of a report. A claimed label, not an
    /// authenticated identity, but the only per-sender signal a channel
    /// message has: MeshCore group text carries no sender key.
    static func channelSenderLabel(in text: String) -> String? {
        guard !text.hasPrefix("MECP/"), let separator = text.range(of: ": ") else { return nil }
        let label = text[..<separator.lowerBound].trimmingCharacters(in: .whitespaces)
        return label.isEmpty ? nil : label
    }

    /// `MECP/<severity>/<codes> [freetext]`. Codes are space-separated,
    /// case preserved as given (the format doesn't document a required
    /// case, and round-tripping exactly what was typed avoids silently
    /// rewriting another client's report).
    var encoded: String {
        let codePart = codes.joined(separator: " ")
        let base = "MECP/\(severity.rawValue)/\(codePart)"
        return freetext.isEmpty ? base : "\(base) \(freetext)"
    }

    /// Parses a stored message's text, accounting for the firmware's
    /// `Name: ` prefix on received channel messages (see
    /// MeshMessageLimits.maxTextBytes(forChannelSenderName:)). Only the
    /// first `": "` is treated as that prefix, and only for channel
    /// messages: DMs and room posts carry no such prefix, so stripping there
    /// would let `anything: MECP/...` masquerade as a report.
    static func parse(messageText text: String, isChannel: Bool) -> MECPReport? {
        if let report = parse(text) { return report }
        guard isChannel, let separator = text.range(of: ": ") else { return nil }
        return parse(String(text[separator.upperBound...]))
    }

    /// `MECP/0/M01 M07 2pax 48.6520,20.1305` -> severity 0, codes
    /// ["M01","M07"], freetext "2pax 48.6520,20.1305". A code is a letter
    /// followed by exactly two digits per the documented format; anything
    /// after the last recognized code token is freetext, not a further
    /// (unparseable) code.
    static func parse(_ text: String) -> MECPReport? {
        guard text.hasPrefix("MECP/") else { return nil }
        let afterPrefix = text.dropFirst("MECP/".count)
        guard let slashIndex = afterPrefix.firstIndex(of: "/") else { return nil }
        let severityPart = afterPrefix[..<slashIndex]
        guard let severityValue = Int(severityPart), let severity = MECPSeverity(rawValue: severityValue) else { return nil }

        let rest = afterPrefix[afterPrefix.index(after: slashIndex)...]
        let tokens = rest.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let codePattern = try? NSRegularExpression(pattern: "^[A-Za-z]\\d{2}$") else { return nil }
        var codes: [String] = []
        var remainingTokens = tokens[...]
        while let first = remainingTokens.first,
              codePattern.firstMatch(in: first, range: NSRange(first.startIndex..., in: first)) != nil {
            codes.append(first)
            remainingTokens = remainingTokens.dropFirst()
        }
        guard !codes.isEmpty else { return nil }
        let freetext = remainingTokens.joined(separator: " ")
        return MECPReport(severity: severity, codes: codes, freetext: freetext)
    }
}
