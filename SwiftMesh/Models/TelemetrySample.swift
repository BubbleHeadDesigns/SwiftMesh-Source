//
//  TelemetrySample.swift
//  SwiftMesh
//
//  One numeric reading from a node, kept for the telemetry history charts:
//  every LPP value in a telemetry reply (this node's own, a repeater's, or
//  a v1.18 telemetry push) plus battery and noise floor from status
//  replies. Keyed by the replying node's 6-byte key prefix, which is all a
//  reply carries. Trimmed to TelemetryHistoryStore.retention.
//

import Foundation
import SwiftData

@Model
public final class TelemetrySample {
    public var deviceProfileID: String
    /// Lowercase hex of the replying node's public-key prefix (6 bytes).
    public var nodeKeyPrefixHex: String
    public var timestamp: Date
    /// What was measured, e.g. "Temperature · ch 1" or "Battery".
    public var seriesName: String
    /// Display unit ("°C", "mV", "dBm"…); empty when none applies.
    public var unit: String
    public var value: Double

    public init(deviceProfileID: String, nodeKeyPrefixHex: String, timestamp: Date, seriesName: String, unit: String, value: Double) {
        self.deviceProfileID = deviceProfileID
        self.nodeKeyPrefixHex = nodeKeyPrefixHex
        self.timestamp = timestamp
        self.seriesName = seriesName
        self.unit = unit
        self.value = value
    }
}
