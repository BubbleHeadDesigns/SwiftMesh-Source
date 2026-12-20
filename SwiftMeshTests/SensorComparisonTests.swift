//
//  SensorComparisonTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
import MeshCore
@testable import SwiftMesh

@Suite("SensorComparison.rows")
@MainActor
struct SensorComparisonTests {
    private func temperature(_ value: Double, channel: UInt8 = 1) -> LPPDataPoint {
        LPPDataPoint(channel: channel, type: .temperature, value: .float(value))
    }

    private func humidity(_ value: Double) -> LPPDataPoint {
        LPPDataPoint(channel: 2, type: .humidity, value: .float(value))
    }

    @Test("one row per measurement, one value per node, gaps as nil")
    func alignsColumns() {
        let rows = SensorComparison.rows(columns: [
            [temperature(21.5), humidity(40)],
            [temperature(18.25)],
        ])
        #expect(rows.count == 2)
        #expect(rows[0].title == "Temperature")
        #expect(rows[0].values == ["21.50 °C", "18.25 °C"])
        #expect(rows[1].title == "Humidity")
        #expect(rows[1].values == ["40.00 %", nil])
    }

    @Test("the same type on two channels gets the channel in its title")
    func distinguishesChannels() {
        let rows = SensorComparison.rows(columns: [[temperature(20, channel: 1), temperature(30, channel: 3)]])
        #expect(rows.map(\.title) == ["Temperature (ch 1)", "Temperature (ch 3)"])
    }

    @Test("no readings means no rows")
    func empty() {
        #expect(SensorComparison.rows(columns: [[], []]).isEmpty)
    }
}
