import SwiftUI
import SwiftData

struct StorageManagementView: View {
    let exportBackup: () -> Void
    @Environment(\.modelContext) private var context
    @Query(sort: \DeviceProfile.displayName) private var radios: [DeviceProfile]
    @AppStorage(MeshLogStorage.maxFileSizeMBKey) private var cap = MeshLogStorage.defaultMaxFileSizeMB
    @State private var profile = ""
    @State private var days = 90
    @State private var category = StorageReview.Category.text
    @State private var report: StorageReview?
    @State private var revision = 0
    @State private var confirming = false
    @State private var failure: String?
    @State private var result: String?

    private var selection: StorageReview.Selection {
        StorageReview.Selection(profile: profile, days: days, category: category)
    }

    var body: some View {
        Form {
            if radios.isEmpty {
                ContentUnavailableView("No saved radios", systemImage: "antenna.radiowaves.left.and.right")
            } else {
                Section {
                    Picker("Radio", selection: $profile) {
                        ForEach(radios, id: \.id) { radio in
                            Text(radio.displayName).tag(radio.id)
                        }
                    }
                    if let result { Text(result).foregroundStyle(.secondary) }
                }
                if let report, report.selection == selection {
                    usage(report)
                }
                Section("Review old messages") {
                    Picker("Older than", selection: $days) {
                        Text("30 days").tag(30)
                        Text("90 days").tag(90)
                        Text("365 days").tag(365)
                    }
                    Picker("Include", selection: $category) {
                        ForEach(StorageReview.Category.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    Text("Open, pinned and recently active chats stay intact. Chats with unread messages, drafts, scheduled sends or unresolved sends are protected. Bookmarks and hidden messages are always kept.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("Recent activity means a message in the last 30 days.").font(.footnote).foregroundStyle(.secondary)
                }
                if let failure {
                    Section { Text(failure).foregroundStyle(.red) }
                } else if let report, report.selection == selection {
                    preview(report)
                } else {
                    ProgressView("Checking saved data…")
                }
                Button("Refresh storage report") { revision += 1 }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Manage Storage")
        .onChange(of: radios.map(\.id), initial: true) { _, ids in
            if !ids.contains(profile) { profile = ids.first ?? "" }
        }
        .onChange(of: selection) { _, _ in result = nil }
        .task(id: Request(selection: selection, revision: revision)) {
            let request = selection
            report = nil
            failure = nil
            guard !request.profile.isEmpty else { return }
            let container = context.container
            let open = StorageVisits.threads(for: request.profile)
            let work = Task.detached(priority: .userInitiated) {
                try StorageReview.scan(request, in: ModelContext(container), open: open)
            }
            do {
                let value = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
                if !Task.isCancelled { report = value }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private struct Request: Equatable {
        let selection: StorageReview.Selection
        let revision: Int
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    @ViewBuilder
    private func usage(_ report: StorageReview) -> some View {
        Section("Saved on this radio profile") {
            LabeledContent("Message text (\(report.messages))", value: size(report.textBytes))
            LabeledContent("Message images (\(report.images))", value: size(report.imageBytes))
            LabeledContent("Contacts", value: report.contacts.formatted())
            LabeledContent("Track points", value: report.tracks.formatted())
            LabeledContent("Heatmap samples", value: report.samples.formatted())
            LabeledContent("Telemetry samples", value: report.telemetry.formatted())
            Text("Estimates include hidden messages. Database overhead, reactions and indexes are excluded. Removing messages may leave space for the database to reuse.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        Section("Diagnostic logs") {
            LabeledContent("This radio", value: size(report.logBytes))
            LabeledContent("Repeaters across all radios", value: size(report.repeaterBytes))
            LabeledContent("Limit per file", value: size(Int64(cap) * 1_048_576))
        }
    }

    private func preview(_ report: StorageReview) -> some View {
        Section("Cleanup preview") {
            LabeledContent("Eligible messages", value: report.candidates.count.formatted())
            LabeledContent("Conversations", value: report.conversations.formatted())
            LabeledContent("Estimated content", value: size(report.removableBytes))
            if !report.candidates.isEmpty {
                Text("Export a backup first. Deletion includes message text, attached images and reactions. It cannot be undone.")
                    .font(.footnote)
                Button("Export App Backup", action: exportBackup)
                Button("Delete reviewed messages…", role: .destructive) { confirming = true }
                    .confirmationDialog("Delete \(report.candidates.count) messages from \(report.radioName)?",
                                        isPresented: $confirming, titleVisibility: .visible) {
                        Button("Delete permanently", role: .destructive) {
                            guard report.selection == selection else { return }
                            do {
                                try report.removeReviewed(in: context.container)
                                result = String(localized: "Deleted \(report.candidates.count) messages.")
                                revision += 1
                            } catch {
                                result = nil
                                failure = error.localizedDescription
                            }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("\(report.selection.category.title) older than \(report.selection.days) days. This removes local history only.")
                    }
            }
        }
    }
}
