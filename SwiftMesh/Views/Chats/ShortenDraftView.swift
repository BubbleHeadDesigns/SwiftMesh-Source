import SwiftUI

struct ShortenDraftView: View {
    @ScaledMetric(relativeTo: .body) private var columnWidth: CGFloat = 240
    let request: DraftShortener
    let apply: (DraftShortener.Proposal) throws -> Bool
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MeshLogStorage.siriAnalysisEnabledKey) private var enabled = false
    @State private var proposal: DraftShortener.Proposal?
    @State private var preparing = true
    @State private var stale = false
    @State private var saveFailed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Message limit · \(request.limit) bytes").font(.headline)
                    if stale {
                        Text("The draft or radio changed. Close this preview and check the draft.")
                    } else if let proposal {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 16) {
                                comparison(proposal)
                            }.frame(minWidth: columnWidth * 2 + 16)
                            VStack(alignment: .leading, spacing: 16) {
                                comparison(proposal)
                            }
                        }
                        Text("Saves \(proposal.saved) bytes").font(.headline)
                        let excess = proposal.text.utf8.count - request.limit
                        if excess > 0 {
                            Text("Still \(excess) bytes over the limit. Trim the original and try again.")
                                .foregroundStyle(Color.accessibleError)
                        }
                        Text(proposal.usedModel ? "Apple Intelligence selected the edits on this device." : "SwiftMesh used local phrase replacements.")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("Check the meaning before replacing your draft. You’ll still need to tap Send.")
                        if saveFailed {
                            Text("Couldn’t save the shorter draft. Your original is unchanged. Try again or cancel.")
                                .foregroundStyle(Color.accessibleError)
                        }
                        Button("Use Shorter Draft") {
                            do {
                                guard enabled, try apply(proposal) else { stale = true; return }
                                dismiss()
                            } catch {
                                saveFailed = true
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(excess > 0)
                        .accessibilityHint("Replaces your draft without sending it.")
                    } else if preparing {
                        ProgressView("Shortening on this device…")
                    } else {
                        Text("No shorter version found. Your draft is unchanged.")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle("Shorten Draft")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #else
            .frame(minWidth: 340, idealWidth: 560, minHeight: 300, idealHeight: 400)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .task(id: request.id) {
            let result = await request.suggest()
            guard !Task.isCancelled, enabled else { return }
            proposal = result
            preparing = false
        }
        .onChange(of: enabled, initial: true) { if !enabled { dismiss() } }
    }

    @ViewBuilder private func comparison(_ proposal: DraftShortener.Proposal) -> some View {
        column("Original", text: request.original, count: request.originalBytes)
        column("Suggested", text: proposal.text, count: proposal.text.utf8.count)
    }

    private func column(_ title: LocalizedStringKey, text: String, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text("\(count) bytes").font(.caption.monospacedDigit())
            Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct DraftComparisonView<Actions: View>: View {
    let local: String
    let saved: String
    @ViewBuilder let actions: () -> Actions
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    version("Your edits", text: local)
                    version("Saved draft", text: saved)
                    Text("Use Saved loads the latest saved version and discards your edits.")
                    Text(local.isEmpty
                         ? "Clear Saved deletes the saved version."
                         : "Keep Mine replaces the saved version with your edits.")
                    actions()
                        .buttonStyle(.bordered)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle("Compare Drafts")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #else
            .frame(minWidth: 340, idealWidth: 480, minHeight: 300, idealHeight: 440)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    private func version(_ title: LocalizedStringKey, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text("\(text.utf8.count) bytes").font(.caption.monospacedDigit())
            if text.isEmpty {
                Text("Empty")
            } else {
                Text(verbatim: text).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }
}
