//
//  DashboardMetricsTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

@Suite("DashboardMetrics")
struct DashboardMetricsTests {
    @Test("battery estimate spans 3.3 V empty to 4.2 V full and is clamped")
    func battery() {
        #expect(DashboardMetrics.batteryPercent(millivolts: 4200) == 100)
        #expect(DashboardMetrics.batteryPercent(millivolts: 3750) == 50)
        #expect(DashboardMetrics.batteryPercent(millivolts: 3300) == 0)
        #expect(DashboardMetrics.batteryPercent(millivolts: 4400) == 100)
        #expect(DashboardMetrics.batteryPercent(millivolts: 3000) == 0)
    }

    @Test("heard recently counts nodes within the last 24 hours")
    func heardRecently() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let dates = [now.addingTimeInterval(-60), now.addingTimeInterval(-23 * 3600), now.addingTimeInterval(-25 * 3600)]
        #expect(DashboardMetrics.heardRecently(dates, now: now) == 2)
    }
}
