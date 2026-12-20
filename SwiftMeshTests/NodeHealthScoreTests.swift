//
//  NodeHealthScoreTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

@Suite("NodeHealthScore")
struct NodeHealthScoreTests {
    private func makeContact(
        snr: Double?,
        hoursAgo: Double,
        outPathLength: UInt8,
        now: Date
    ) -> PersistedContact {
        PersistedContact(
            id: "abc",
            deviceProfileID: "profile",
            publicKeyHex: "abc",
            typeRawValue: 0,
            flagsRawValue: 0,
            advertisedName: "Test",
            lastAdvertisement: now.addingTimeInterval(-hoursAgo * 3600),
            lastModified: now,
            latitude: 0,
            longitude: 0,
            outPathLength: outPathLength,
            outPathHex: "",
            bestRecordedSNR: snr
        )
    }

    @Test("strong signal, just heard, direct path scores near the top")
    func bestCase() {
        let now = Date()
        let contact = makeContact(snr: 8, hoursAgo: 0.1, outPathLength: 0, now: now)
        let breakdown = NodeHealthScore.breakdown(for: contact, now: now)
        #expect(breakdown.total == 100)
        #expect(NodeHealthScore.color(for: breakdown.total) == .green)
    }

    @Test("never-received SNR and a stale advert score at the bottom, not negative")
    func worstCase() {
        let now = Date()
        let contact = makeContact(snr: nil, hoursAgo: 200, outPathLength: 0xFF, now: now)
        let breakdown = NodeHealthScore.breakdown(for: contact, now: now)
        #expect(breakdown.signalPoints == 0)
        #expect(breakdown.recencyPoints == 0)
        #expect(breakdown.total >= 0)
        #expect(NodeHealthScore.color(for: breakdown.total) == .red)
    }

    @Test("flood routing gets partial path credit, not zero")
    func floodRoutingPartialCredit() {
        let now = Date()
        let contact = makeContact(snr: 3, hoursAgo: 1, outPathLength: 0xFF, now: now)
        let breakdown = NodeHealthScore.breakdown(for: contact, now: now)
        #expect(breakdown.pathPoints == 8)
    }

    @Test("negative SNR never pushes the signal component below zero")
    func negativeSNRFloorsAtZero() {
        let now = Date()
        let contact = makeContact(snr: -20, hoursAgo: 0, outPathLength: 0, now: now)
        let breakdown = NodeHealthScore.breakdown(for: contact, now: now)
        #expect(breakdown.signalPoints == 0)
    }
}
