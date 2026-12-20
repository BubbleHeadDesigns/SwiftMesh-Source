//
//  TelemetryHistoryTests.swift
//  SwiftMeshTests
//

import Testing
import SwiftData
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

    @MainActor @Test func snrColorBands() {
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

extension TelemetryHistoryTests {
    @MainActor @Test func recordedObservationsRespectMeasurementTimeAndRetention() throws {
        let store = try ModelContainer(for: TelemetrySample.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let history = TelemetryHistoryStore(modelContext: store.mainContext)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let key = Data(repeating: 0xab, count: 6)
        func record(_ date: Date?, value: UInt8) {
            let frame = TelemetryResponse(publicKeyPrefix: key, tag: nil, rawData: Data([1, 0x67, 0, value]),
                                          timestamp: date, isPush: date != nil)
            history.record(frame, deviceProfileID: "a", at: now)
        }
        record(nil, value: 200)
        record(now.addingTimeInterval(-86400), value: 210)
        record(now.addingTimeInterval(-TelemetryHistoryStore.retention), value: 220)
        record(now.addingTimeInterval(-TelemetryHistoryStore.retention - 1), value: 230)
        record(now.addingTimeInterval(1), value: 240)
        let samples = try ModelContext(store).fetch(FetchDescriptor<TelemetrySample>(sortBy: [SortDescriptor(\.timestamp)]))
        #expect(samples.map(\.value) == [22, 21, 20])
        #expect(samples.allSatisfy { $0.deviceProfileID == "a" && $0.nodeKeyPrefixHex == "abababababab" && $0.unit == "°C" })
        let day = TelemetryHistoryStore.visible(samples, duration: 86400, now: now)
        #expect(day.map(\.value) == [21, 20])
        #expect(day.last?.timestamp == now)
    }

    @MainActor @Test func delayedPushCannotReplaceLatestOrPromoteFutureReadings() {
        let now = Date.now
        func frame(_ offset: Double) -> TelemetryResponse {
            TelemetryResponse(publicKeyPrefix: Data(repeating: 1, count: 6), tag: nil,
                              rawData: Data(), timestamp: now.addingTimeInterval(offset), isPush: true)
        }
        #expect(DiagnosticsService.shouldDisplayPush(frame(-2), after: frame(-3), now: now))
        #expect(!DiagnosticsService.shouldDisplayPush(frame(-3), after: frame(-2), now: now))
        #expect(!DiagnosticsService.shouldDisplayPush(frame(1), after: nil, now: now))
        #expect(!DiagnosticsService.shouldDisplayPush(frame(-3_000_000), after: nil, now: now))
    }

    @MainActor @Test func invalidNumbersAndLegacyFutureRowsStayOutOfCharts() {
        let points = [Double.nan, .infinity, -.infinity, 1].map {
            LPPDataPoint(channel: 1, type: .voltage, value: .float($0))
        }
        let now = Date.now
        let samples = TelemetryHistoryStore.samples(from: points, deviceProfileID: "a", nodeKeyPrefixHex: "b",
                                                    timestamp: now.addingTimeInterval(60))
        #expect(samples.map(\.value) == [1])
        #expect(TelemetryHistoryStore.visible(samples, duration: 86400, now: now).isEmpty)
    }
}
