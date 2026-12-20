//
//  MECPReportCard.swift
//  SwiftMesh
//
//  Renders a parsed MECP report inline in a message bubble instead of its
//  raw `MECP/<severity>/<codes> [freetext]` text.
//

import SwiftUI

struct MECPReportCard: View {
    let report: MECPReport

    private var color: Color {
        switch report.severity {
        case .mayday: .red
        case .urgent: .orange
        case .safety: .yellow
        case .routine: .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(report.isDrill ? "DRILL: \(report.severity.label)" : report.severity.label, systemImage: "light.beacon.max.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(color)
            Text(report.codes.map { "\($0) (\(MECPCode.label(for: $0) ?? "unknown code"))" }.joined(separator: ", "))
                .font(.caption)
                .foregroundStyle(.secondary)
            if !report.freetext.isEmpty {
                Text(report.freetext)
                    .font(.body)
            }
        }
        .padding(8)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(color.opacity(0.4)))
    }
}
