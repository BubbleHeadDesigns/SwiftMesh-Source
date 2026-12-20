//
//  RadioRegionPreset.swift
//  SwiftMesh
//
//  Regional LoRa radio presets for the Device tab's Radio section — added
//  after a node kept getting reconfigured to the wrong region by hand
//  (a plain "type in the frequency" field has no guardrail against that).
//
//  Values are the numbers MeshCore's own community actually ships/uses,
//  not derived or guessed: USA/Canada from the official docs FAQ
//  (docs.meshcore.io/faq — "USA/Canada (Recommended) preset is
//  910.525MHz, SF7, BW62.5, CR5"), Europe/UK cross-confirmed by
//  meshcore.ch's settings page ("the default setting for pretty much all
//  of Europe and the UK") AND by matching the exact value this app found
//  already configured on a real EU-region node. Other regions (Australia,
//  NZ, Asia) were deliberately left out: every source checked for them
//  disagreed with the others (Perth vs. general-AU vs. Victoria all quote
//  different frequencies), so there's no single trustworthy "Australia"
//  preset to encode — a wrong guess here is worse than no entry, since it
//  would put a real transmitter on the wrong frequency. TX power isn't
//  part of a preset; it stays a separate manual field since it depends on
//  antenna gain and local limits, not region alone.
//

import Foundation

struct RadioRegionPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let frequencyMHz: Double
    let bandwidthKHz: Double
    let spreadingFactor: Int
    let codingRate: Int

    static let usaCanada = RadioRegionPreset(
        id: "us", name: "USA / Canada", frequencyMHz: 910.525, bandwidthKHz: 62.5, spreadingFactor: 7, codingRate: 5
    )
    static let europeUK = RadioRegionPreset(
        id: "eu", name: "Europe / UK", frequencyMHz: 869.618, bandwidthKHz: 62.5, spreadingFactor: 8, codingRate: 8
    )

    static let all: [RadioRegionPreset] = [.usaCanada, .europeUK]
}

extension RadioRegionPreset {
    /// Match the current draft, including after edits and radio readback.
    /// TX power is independent of the region and never participates.
    static func matching(frequency: String, bandwidth: String, sf: String, rate: String) -> Self? {
        let values = [frequency, bandwidth, sf, rate].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let mhz = Double(values[0]), let khz = Double(values[1]),
              let factor = Int(values[2]), let coding = Int(values[3]) else { return nil }
        return all.first {
            $0.frequencyMHz == mhz && $0.bandwidthKHz == khz &&
                $0.spreadingFactor == factor && $0.codingRate == coding
        }
    }
}
