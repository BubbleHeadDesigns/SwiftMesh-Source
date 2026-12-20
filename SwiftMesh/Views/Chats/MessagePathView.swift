//
//  MessagePathView.swift
//  SwiftMesh
//
//  Shows the hops a message's path resolves to — real per-message hop
//  hashes when MessagingCenter managed to correlate one from the RX log
//  stream (see its correlatePath doc comment), or the routing path
//  currently stored for the sending contact as a fallback for direct
//  messages when no live correlation was captured (e.g. Diagnostics
//  wasn't attached in time). Purely a display shell — ChatDetailView
//  decides which source applies and resolves hop hashes to contact names.
//

import SwiftUI

struct MessagePathView: View {
    let title: String
    let hops: [String]
    let isReal: Bool
    let emptyMessage: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if hops.isEmpty {
                    Text(emptyMessage).font(.callout).foregroundStyle(.secondary)
                } else {
                    Section(isReal ? "Actual Path" : "Known Path to This Contact") {
                        ForEach(Array(hops.enumerated()), id: \.offset) { index, hop in
                            LabeledContent("Hop \(index + 1)", value: hop)
                        }
                    }
                    if !isReal {
                        Text("No live path data was captured for this specific message — showing the path currently stored for this contact instead.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(title)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 320)
        #endif
    }
}
