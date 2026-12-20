//
//  NodeHealthScore.swift
//  SwiftMesh
//
//  A composite 0-100 health badge per contact, adapted to what SwiftMesh
//  actually knows passively about a remote node. Unlike a connected
//  companion's own battery/queue depth, a contact's battery and airtime
//  load are never passively observed — they'd need an explicit Remote
//  Telemetry/Status query per node, which this intentionally doesn't do
//  (scoring every row in a large contact list would mean dozens of radio
//  round trips). So the three weighted factors are the ones this app
//  reliably has for every contact already: best recorded signal, how
//  recently it was heard, and the advertised path's hop count.
//

import Foundation
import MeshCore
import SwiftUI

enum NodeHealthScore {
    struct Breakdown {
        let signalPoints: Int
        let recencyPoints: Int
        let pathPoints: Int

        var total: Int { signalPoints + recencyPoints + pathPoints }
    }

    /// 50 points max. No recorded SNR (never received a message from this
    /// contact, only heard its advert) scores 0 rather than assuming
    /// anything — matches the existing diagnostics "don't overclaim" rule.
    private static func signalPoints(for snr: Double?) -> Int {
        guard let snr else { return 0 }
        if snr >= 5 { return 50 }
        if snr >= 0 { return 25 + Int((snr / 5) * 25) }
        return max(0, 25 + Int(snr * 5))
    }

    /// 35 points max, decaying with time since the contact was last heard
    /// (any advert or message, via `lastAdvertisement`).
    private static func recencyPoints(for lastAdvertisement: Date, now: Date) -> Int {
        let hours = now.timeIntervalSince(lastAdvertisement) / 3600
        switch hours {
        case ..<1: return 35
        case ..<6: return 25
        case ..<24: return 15
        case ..<72: return 5
        default: return 0
        }
    }

    /// 15 points max. A flood-routed contact (no fixed path recorded) gets
    /// partial credit rather than zero — flood routing isn't necessarily
    /// unhealthy, just unmeasured, so it shouldn't score the same as a
    /// contact heard with a long, fragile multi-hop path.
    private static func pathPoints(for contact: PersistedContact) -> Int {
        if contact.isFloodPath { return 8 }
        guard let decoded = decodePathLen(contact.outPathLength) else { return 0 }
        switch decoded.hopCount {
        case 0: return 15
        case 1: return 10
        case 2: return 6
        default: return 2
        }
    }

    static func breakdown(for contact: PersistedContact, now: Date = .now) -> Breakdown {
        Breakdown(
            signalPoints: signalPoints(for: contact.bestRecordedSNR),
            recencyPoints: recencyPoints(for: contact.lastAdvertisement, now: now),
            pathPoints: pathPoints(for: contact)
        )
    }

    static func score(for contact: PersistedContact, now: Date = .now) -> Int {
        breakdown(for: contact, now: now).total
    }

    /// Matches the three-tier green/yellow/red convention already used for
    /// per-message SNR elsewhere in the app (e.g. the Map tab's marker
    /// color), just reused against the composite score instead of a raw dB
    /// value.
    static func color(for score: Int) -> Color {
        if score >= 70 { return .green }
        if score >= 40 { return .yellow }
        return .red
    }
}
