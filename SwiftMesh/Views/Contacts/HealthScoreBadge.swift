//
//  HealthScoreBadge.swift
//  SwiftMesh
//
//  Compact node-health badge (see NodeHealthScore) for contact rows and
//  detail views. Tapping/long-pressing shows the signal/recency/path
//  breakdown via a tooltip-style popover rather than a modal, since this is
//  a glanceable secondary detail, not a primary action.
//

import SwiftUI

struct HealthScoreBadge: View {
    let contact: PersistedContact
    @State private var showingBreakdown = false

    private var breakdown: NodeHealthScore.Breakdown { NodeHealthScore.breakdown(for: contact) }

    var body: some View {
        Button {
            showingBreakdown = true
        } label: {
            Text("\(breakdown.total)")
                .font(.caption2.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .frame(width: 28, height: 20)
                .background(NodeHealthScore.color(for: breakdown.total), in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Node health score \(breakdown.total) of 100")
        .popover(isPresented: $showingBreakdown) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Node Health: \(breakdown.total)/100").font(.headline)
                LabeledContent("Signal", value: "\(breakdown.signalPoints)/50")
                LabeledContent("Recency", value: "\(breakdown.recencyPoints)/35")
                LabeledContent("Path", value: "\(breakdown.pathPoints)/15")
                Text("Based only on what this companion has passively heard from this contact — not a live query.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .frame(width: 240)
        }
    }
}
