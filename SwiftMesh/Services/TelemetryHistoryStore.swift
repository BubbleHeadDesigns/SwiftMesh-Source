//
//  TelemetryHistoryStore.swift
//  SwiftMesh
//
//  Turns telemetry and status replies into TelemetrySample rows. Fed by
//  DiagnosticsService, which already sees every event the node sends, so
//  replies are recorded however they were asked for (Device tab, repeater
//  admin, Siri, a v1.18 push).
//

import Foundation
import SwiftData
import MeshCore

@MainActor
final class TelemetryHistoryStore {
    /// How long samples are kept.
    static let retention: TimeInterval = 30 * 24 * 3600
    private let modelContext: ModelContext
    private var lastPruneAt: Date = .distantPast

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    func record(_ response: TelemetryResponse, deviceProfileID: String, at now: Date = .now) {
        let timestamp = response.timestamp ?? now
        guard timestamp <= now, now.timeIntervalSince(timestamp) <= Self.retention else { return }
        let samples = Self.samples(from: response.dataPoints, deviceProfileID: deviceProfileID,
                                   nodeKeyPrefixHex: response.publicKeyPrefix.prefix(6).hexString,
                                   timestamp: timestamp)
        insert(samples, now: now)
    }

    func record(_ status: StatusResponse, deviceProfileID: String, at now: Date = .now) {
        let key = status.publicKeyPrefix.prefix(6).hexString
        insert([
            TelemetrySample(deviceProfileID: deviceProfileID, nodeKeyPrefixHex: key, timestamp: now,
                            seriesName: String(localized: "Battery"), unit: "mV", value: Double(status.battery)),
            TelemetrySample(deviceProfileID: deviceProfileID, nodeKeyPrefixHex: key, timestamp: now,
                            seriesName: String(localized: "Noise Floor"), unit: "dBm", value: Double(status.noiseFloor)),
        ], now: now)
    }

    /// The plottable readings in an LPP frame: one sample per scalar value
    /// (vectors, GPS, colors and timestamps aren't charted).
    nonisolated static func samples(from points: [LPPDataPoint], deviceProfileID: String, nodeKeyPrefixHex: String, timestamp: Date) -> [TelemetrySample] {
        points.compactMap { point in
            let value: Double
            switch point.value {
            case let .float(number): value = number
            case let .integer(number): value = Double(number)
            case let .digital(isOn): value = isOn ? 1 : 0
            default: return nil
            }
            guard value.isFinite else { return nil }
            return TelemetrySample(
                deviceProfileID: deviceProfileID,
                nodeKeyPrefixHex: nodeKeyPrefixHex.lowercased(),
                timestamp: timestamp,
                seriesName: "\(point.typeName) · ch \(point.channel)",
                unit: unit(for: point.type),
                value: value
            )
        }
    }

    nonisolated static func unit(for type: LPPSensorType) -> String {
        switch type {
        case .temperature: "°C"
        case .humidity, .percentage: "%"
        case .barometer: "hPa"
        case .voltage: "V"
        case .current: "A"
        case .power: "W"
        case .altitude, .distance: "m"
        case .illuminance: "lx"
        case .concentration: "ppm"
        default: ""
        }
    }

    static func visible(_ samples: [TelemetrySample], duration: TimeInterval, now: Date) -> [TelemetrySample] {
        let cutoff = now.addingTimeInterval(-duration)
        return samples.filter { $0.value.isFinite && $0.timestamp >= cutoff && $0.timestamp <= now }
    }

    private func insert(_ samples: [TelemetrySample], now: Date) {
        guard !samples.isEmpty else { return }
        samples.forEach(modelContext.insert)
        pruneIfDue(now: now)
        try? modelContext.save()
    }

    /// At most hourly, so a busy push stream doesn't delete on every reply.
    private func pruneIfDue(now: Date) {
        guard now.timeIntervalSince(lastPruneAt) > 3600 else { return }
        lastPruneAt = now
        let cutoff = now.addingTimeInterval(-Self.retention)
        try? modelContext.delete(model: TelemetrySample.self, where: #Predicate { $0.timestamp < cutoff })
    }
}
