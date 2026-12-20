//
//  TelemetryHistoryTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
import MeshCore
@testable import SwiftMesh

struct TelemetryHistoryTests {
    @Test func scalarLPPValuesBecomeSamplesWithUnits() {
        let points = [
            LPPDataPoint(channel: 1, type: .voltage, value: .float(4.12)),
            LPPDataPoint(channel: 2, type: .temperature, value: .float(23.5)),
            LPPDataPoint(channel: 3, type: .gps, value: .gps(latitude: 1, longitude: 2, altitude: 3)),
            LPPDataPoint(channel: 4, type: .digitalInput, value: .digital(true)),
        ]
        let samples = TelemetryHistoryStore.samples(from: points, deviceProfileID: "p", nodeKeyPrefixHex: "ABCDEF012345", timestamp: .now)
        #expect(samples.count == 3)  // GPS isn't charted
        #expect(samples.map(\.unit) == ["V", "°C", ""])
        #expect(samples.map(\.value) == [4.12, 23.5, 1])
        #expect(samples.allSatisfy { $0.nodeKeyPrefixHex == "abcdef012345" })
        #expect(samples[1].seriesName.hasSuffix("ch 2"))
    }

    @Test func linkCheckSummaryAveragesRepliesOnly() {
        let result = RepeaterAdminService.summarizeLinkCheck(attempts: 3, roundTrips: [2, 4], lastReply: nil)
        #expect(result.replies == 2)
        #expect(result.averageRoundTrip == 3)
        #expect(RepeaterAdminService.summarizeLinkCheck(attempts: 3, roundTrips: [], lastReply: nil).averageRoundTrip == nil)
    }

    @Test func snrColorBands() {
        #expect(NeighbourSNRMapView.color(forSNR: 7) == .green)
        #expect(NeighbourSNRMapView.color(forSNR: 1) == .yellow)
        #expect(NeighbourSNRMapView.color(forSNR: -6) == .red)
    }
}

struct ContactSyncCountCheckTests {
    @Test func fullFetchOnlyWhenTheAppHasFewerThanTheRadio() {
        #expect(ContactSyncService.needsFullFetch(reportedTotal: 114, localCount: 113))
        #expect(!ContactSyncService.needsFullFetch(reportedTotal: 114, localCount: 114))
        // Blocked/annotated rows are kept after the radio drops them.
        #expect(!ContactSyncService.needsFullFetch(reportedTotal: 110, localCount: 114))
        #expect(!ContactSyncService.needsFullFetch(reportedTotal: nil, localCount: 0))
    }

    @Test func recognisesFirmwareErrorReplies() {
        #expect(RepeaterAdminService.isErrorReply("ERR: clock cannot go backwards"))
        #expect(RepeaterAdminService.isErrorReply("(ERR: clock cannot go backwards)"))
        #expect(RepeaterAdminService.isErrorReply("Err - not empty"))
        #expect(!RepeaterAdminService.isErrorReply("OK - clock set: 18:30 - 30/11/2026 UTC"))
        #expect(!RepeaterAdminService.isErrorReply("OK - (flood allowed)"))
    }
}
