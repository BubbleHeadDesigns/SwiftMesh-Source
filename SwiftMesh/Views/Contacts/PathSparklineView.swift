//
//  PathSparklineView.swift
//  SwiftMesh
//
//  A small per-hop SNR bar chart for a contact's last trace result (see
//  PersistedContact.lastTraceHopSNRs) — mirrors mesh-client's per-repeater
//  "Path" sparkline, adapted to SwiftMesh's single Contacts list instead of
//  a separate Repeaters panel.
//

import SwiftUI

struct PathSparklineView: View {
    let hopSNRs: [Double]

    /// Matches the existing green/orange/red SNR convention used elsewhere
    /// (Map tab marker color, heatmap cells).
    private func color(for snr: Double) -> Color {
        if snr >= 5 { return .green }
        if snr >= 0 { return .orange }
        return .red
    }

    /// Bars are scaled within a fixed, realistic LoRa SNR range rather than
    /// the min/max of this one trace — a single-hop trace would otherwise
    /// always render as one full-height bar regardless of how weak it
    /// actually was.
    private let minSNR = -20.0
    private let maxSNR = 10.0

    private func height(for snr: Double, maxHeight: CGFloat) -> CGFloat {
        let clamped = min(max(snr, minSNR), maxSNR)
        let fraction = (clamped - minSNR) / (maxSNR - minSNR)
        return max(4, CGFloat(fraction) * maxHeight)
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(Array(hopSNRs.enumerated()), id: \.offset) { index, snr in
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color(for: snr))
                        .frame(width: 10, height: height(for: snr, maxHeight: 36))
                    Text("\(index + 1)")
                        .font(.system(size: 8))
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Hop \(index + 1): \(String(format: "%.1f", snr)) dB SNR")
            }
        }
        .frame(height: 50, alignment: .bottom)
    }
}
