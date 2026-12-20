//
//  QuickReplyOptionsTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

@Suite("QuickReplyOptions.details")
@MainActor
struct QuickReplyOptionsTests {
    private let receivedAt = Date(timeIntervalSince1970: 1_800_000_000)

    private func details(
        location: Bool = true, signal: Bool = true, hops: Bool = true, time: Bool = true,
        label: String? = "Shelby, NC"
    ) -> [String] {
        QuickReplyOptions.details(
            locationLabel: label, snr: 7.25, rssi: -98, hopDetail: "2 hop(s)", heardRepeats: 3,
            receivedAt: receivedAt,
            includeLocation: location, includeSignal: signal, includeHops: hops, includeTime: time
        )
    }

    @Test("all parts on includes location, signal, hops, repeats and time in order")
    func allOn() {
        let result = details()
        #expect(result.count == 6)
        #expect(result[0] == "Shelby, NC")
        #expect(result[1] == "SNR 7.2 dB" || result[1] == "SNR 7.3 dB")
        #expect(result[2] == "RSSI -98 dBm")
        #expect(result[3] == "2 hop(s)")
        #expect(result[4] == "3 repeat(s) heard")
        #expect(result[5].hasPrefix("rx "))
    }

    @Test("each switch removes only its own part")
    func eachSwitch() {
        #expect(!details(location: false).contains("Shelby, NC"))
        #expect(!details(signal: false).contains { $0.hasPrefix("SNR") || $0.hasPrefix("RSSI") })
        #expect(!details(hops: false).contains { $0.contains("hop") || $0.contains("repeat") })
        #expect(!details(time: false).contains { $0.hasPrefix("rx ") })
        #expect(details(location: false, signal: false, hops: false, time: false).isEmpty)
    }

    @Test("an empty location label is skipped")
    func emptyLabelSkipped() {
        #expect(details(label: "").count == 5)
        #expect(details(label: nil).count == 5)
    }
}
