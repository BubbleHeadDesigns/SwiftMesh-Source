//
//  SpectrumMetricsTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

@Suite("SpectrumMetrics")
struct SpectrumMetricsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("packets per minute counts only the last 60 seconds")
    func packetsPerMinute() {
        let times = [now.addingTimeInterval(-5), now.addingTimeInterval(-59), now.addingTimeInterval(-61), now.addingTimeInterval(-300)]
        #expect(SpectrumMetrics.packetsPerMinute(receiveTimes: times, now: now) == 2)
    }

    @Test("per-minute buckets are oldest first and count each minute")
    func perMinute() {
        let times = [now.addingTimeInterval(-10), now.addingTimeInterval(-20), now.addingTimeInterval(-70), now.addingTimeInterval(-400)]
        let buckets = SpectrumMetrics.perMinute(receiveTimes: times, now: now, minutes: 3)
        #expect(buckets.map(\.minutesAgo) == [2, 1, 0])
        #expect(buckets.map(\.count) == [0, 1, 2])
    }

    @Test("signal margin is RSSI above the noise floor")
    func margin() {
        #expect(SpectrumMetrics.signalMargin(lastRSSI: -95, noiseFloor: -110) == 15)
    }

    @Test("airtime share is TX plus RX over uptime, capped at 100%")
    func airtime() {
        #expect(SpectrumMetrics.airtimeShare(txSeconds: 30, rxSeconds: 70, uptimeSeconds: 1000) == 0.1)
        #expect(SpectrumMetrics.airtimeShare(txSeconds: 900, rxSeconds: 900, uptimeSeconds: 1000) == 1)
        #expect(SpectrumMetrics.airtimeShare(txSeconds: 1, rxSeconds: 1, uptimeSeconds: 0) == nil)
    }
}

struct SpectrumChartMetricsTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func sample(_ seconds: TimeInterval, noise: Double, rssi: Double) -> RadioHistorySample {
        RadioHistorySample(timestamp: base.addingTimeInterval(seconds), noiseFloor: noise, rssi: rssi, snr: 0)
    }

    @Test func nearestSamplePicksClosestInTime() {
        let samples = [sample(0, noise: -120, rssi: -100), sample(10, noise: -118, rssi: -90), sample(20, noise: -119, rssi: -95)]
        #expect(SpectrumMetrics.nearestSample(to: base.addingTimeInterval(12), in: samples)?.rssi == -90)
        #expect(SpectrumMetrics.nearestSample(to: base.addingTimeInterval(-50), in: samples)?.rssi == -100)
        #expect(SpectrumMetrics.nearestSample(to: base, in: []) == nil)
    }

    @Test func waterfallBinsBothReadingsPerSampleIntoMinuteRows() {
        // base is a whole minute; two samples in the first minute, one in the next.
        let samples = [sample(0, noise: -121, rssi: -96), sample(30, noise: -122, rssi: -99), sample(70, noise: -121, rssi: -80)]
        let cells = SpectrumMetrics.waterfall(samples)
        #expect(cells.reduce(0) { $0 + $1.count } == 6)
        let firstRow = cells.filter { $0.rowStart == base }
        #expect(firstRow.first { $0.levelLow == -125 }?.count == 2)  // -121 and -122
        #expect(firstRow.first { $0.levelLow == -100 }?.count == 2)  // -96 and -99
        #expect(cells.contains { $0.rowStart == base.addingTimeInterval(60) && $0.levelLow == -80 })
    }
}

extension SpectrumMetricsTests {
    @Test func exactMinuteBoundaries() {
        let times = [-900.0, -899.9, -120, -60, -59.99, 0, 0.001].map { now.addingTimeInterval($0) }
        let buckets = SpectrumMetrics.perMinute(receiveTimes: times, now: now, minutes: 15)
        #expect(buckets.first?.count == 1)
        #expect(buckets.suffix(3).map(\.count) == [1, 1, 2])
        #expect(buckets.last?.count == SpectrumMetrics.packetsPerMinute(receiveTimes: times, now: now))
        #expect(buckets.reduce(0) { $0 + $1.count } == 5)
    }

    @Test func invalidHistory() {
        let times = [Date(timeIntervalSince1970: -.infinity), Date(timeIntervalSince1970: .nan)]
        #expect(SpectrumMetrics.perMinute(receiveTimes: times, now: now, minutes: -1).isEmpty)
        #expect(SpectrumMetrics.perMinute(receiveTimes: times, now: now, minutes: 1).first?.count == 0)
    }

    @Test func sampleFreshness() {
        #expect(!SpectrumMetrics.isCurrent(sample: nil, now: now))
        #expect(SpectrumMetrics.isCurrent(sample: now.addingTimeInterval(-30), now: now))
        #expect(!SpectrumMetrics.isCurrent(sample: now.addingTimeInterval(-30.1), now: now))
        #expect(!SpectrumMetrics.isCurrent(sample: now.addingTimeInterval(1), now: now))
    }
}
