//
//  RadioSettingsValidator.swift
//  SwiftMesh
//
//  Range checks for radio parameters before they're written to a node,
//  locally or to a remote repeater. A wrong value takes the node off the
//  mesh, and a remote hilltop repeater may then need a site visit, so
//  typos ("91.5" for 915, "8695.25" for 869.525) are refused here instead
//  of being silently clamped by the packet builder (which used to turn 91.5
//  into 150 MHz and report success).
//
//  Ranges follow the MeshCore packet builder's own limits; bandwidth must
//  be one of the standard LoRa bandwidths the radios actually support.
//

import Foundation

struct RadioSettings: Equatable {
    let frequencyMHz: Double
    let bandwidthKHz: Double
    let spreadingFactor: Int
    let codingRate: Int
    let txPowerDBm: Int

    var summary: String {
        "\(Self.format(frequencyMHz)) MHz, BW \(Self.format(bandwidthKHz)) kHz, SF \(spreadingFactor), CR \(codingRate), TX \(txPowerDBm) dBm"
    }

    private static func format(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...4)).grouping(.never))
    }
}

enum RadioSettingsValidator {
    static let frequencyRangeMHz: ClosedRange<Double> = 150...2_500
    static let standardBandwidthsKHz: [Double] = [7.8, 10.4, 15.6, 20.8, 31.25, 41.7, 62.5, 125, 250, 500]
    static let spreadingFactorRange: ClosedRange<Int> = 5...12
    static let codingRateRange: ClosedRange<Int> = 5...8
    static let minTxPowerDBm = -9
    /// Used when the node's own maximum isn't known (a remote repeater).
    static let fallbackMaxTxPowerDBm = 30

    /// Returns the parsed settings, or every problem found (so the user can
    /// fix them all at once rather than one per attempt).
    static func validate(
        frequency: String, bandwidth: String, spreadingFactor: String, codingRate: String, txPower: String,
        maxTxPowerDBm: Int?
    ) -> Result<RadioSettings, RadioSettingsError> {
        var problems: [String] = []
        let frequencyMHz = Double(frequency.trimmingCharacters(in: .whitespaces))
        let bandwidthKHz = Double(bandwidth.trimmingCharacters(in: .whitespaces))
        let sf = Int(spreadingFactor.trimmingCharacters(in: .whitespaces))
        let cr = Int(codingRate.trimmingCharacters(in: .whitespaces))
        let tx = Int(txPower.trimmingCharacters(in: .whitespaces))
        let maxTx = maxTxPowerDBm ?? fallbackMaxTxPowerDBm

        if let frequencyMHz, frequencyMHz.isFinite, frequencyRangeMHz.contains(frequencyMHz) {} else {
            problems.append("Frequency must be between 150 and 2500 MHz (for example 869.525 or 910.525).")
        }
        if let bandwidthKHz, standardBandwidthsKHz.contains(where: { abs($0 - bandwidthKHz) < 0.05 }) {} else {
            problems.append("Bandwidth must be a standard LoRa bandwidth: \(standardBandwidthsKHz.map { RadioSettings.formatForMessage($0) }.joined(separator: ", ")) kHz.")
        }
        if let sf, spreadingFactorRange.contains(sf) {} else {
            problems.append("Spreading factor must be 5 to 12.")
        }
        if let cr, codingRateRange.contains(cr) {} else {
            problems.append("Coding rate must be 5 to 8.")
        }
        if let tx, (minTxPowerDBm...max(minTxPowerDBm, maxTx)).contains(tx) {} else {
            problems.append("TX power must be \(minTxPowerDBm) to \(maxTx) dBm\(maxTxPowerDBm == nil ? "" : " (this node's maximum)").")
        }

        guard problems.isEmpty, let frequencyMHz, let bandwidthKHz, let sf, let cr, let tx else {
            return .failure(RadioSettingsError(problems: problems))
        }
        let snappedBandwidth = standardBandwidthsKHz.min(by: { abs($0 - bandwidthKHz) < abs($1 - bandwidthKHz) }) ?? bandwidthKHz
        return .success(RadioSettings(
            frequencyMHz: frequencyMHz, bandwidthKHz: snappedBandwidth,
            spreadingFactor: sf, codingRate: cr, txPowerDBm: tx
        ))
    }
}

struct RadioSettingsError: Error, Equatable {
    let problems: [String]
    var message: String { problems.joined(separator: " ") }
}

extension RadioSettings {
    static func formatForMessage(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never))
    }
}
