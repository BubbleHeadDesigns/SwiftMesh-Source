//
//  ScheduledMessagesListView.swift
//  SwiftMesh
//
//  Lists this conversation's pending Schedule Send entries with a Cancel
//  per row. MessagingCenter's own periodic check deletes a row once it
//  actually fires — cancelling here before then is just an ordinary delete.
//

import SwiftUI
import SwiftData

struct ScheduledMessagesListView: View {
    let scheduledMessages: [ScheduledMessage]
    @State private var failure: LocalizedStringKey?
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 30)) { tick in
                Form {
                    ForEach(scheduledMessages) { scheduled in
                        let state = scheduled.deliveryState(at: tick.date)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(scheduled.text)
                                .lineLimit(state == .expired || state == .restored ? nil : 2)
                                .textSelection(.enabled)
                            Text(scheduled.scheduledAt, format: .dateTime.month().day().hour().minute())
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if scheduled.threadID.hasPrefix("channel:"), state != .expired && state != .restored {
                                if scheduled.channelFingerprint == nil {
                                    Label("Original channel unknown. Cancel and schedule again.", systemImage: "exclamationmark.triangle")
                                        .font(.caption)
                                } else {
                                    Text("Requires a matching channel key on the radio.")
                                        .font(.caption)
                                }
                            }
                            switch state {
                            case .upcoming:
                                Text(scheduled.scheduledAt, style: .relative)
                                    .font(.caption)
                            case .due:
                                Text("Expires at \(scheduled.scheduledAt.addingTimeInterval(ScheduledMessage.deliveryWindow), style: .time)")
                                    .font(.caption)
                            case .restored:
                                Label("Restored · Copy and schedule again to send", systemImage: "clock.arrow.circlepath")
                                    .font(.caption)
                                Button("Remove", role: .destructive) { cancel(scheduled) }
                                    .buttonStyle(.borderless)
                            case .expired:
                                Label("Expired · Automatic sending stopped", systemImage: "clock.badge.exclamationmark")
                                    .font(.caption)
                                Button("Remove", role: .destructive) { cancel(scheduled) }
                                    .buttonStyle(.borderless)
                            }
                        }
                        .swipeActions {
                            if state != .expired && state != .restored {
                                Button("Cancel", role: .destructive) { cancel(scheduled) }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            }
            .alert("Couldn’t remove scheduled message", isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) {
                Button("OK") { failure = nil }
            } message: {
                if let failure { Text(failure) }
            }
            .navigationTitle("Scheduled Messages")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
    }

    private func cancel(_ scheduled: ScheduledMessage) {
        guard scheduled.modelContext != nil, !scheduled.isDeleted else {
            failure = "This message is no longer pending. Check the chat to see whether it was sent."
            return
        }
        do {
            try ScheduledMessageQueue(container: modelContext.container).cancel(
                id: scheduled.id, profile: scheduled.deviceProfileID, threadID: scheduled.threadID
            )
        } catch ScheduledMessageQueue.QueueError.noLongerPending {
            failure = "This message is no longer pending. Check the chat to see whether it was sent."
        } catch {
            if scheduled.restoredForReview {
                failure = "The restored message is still in the list. Try removing it again."
            } else if scheduled.deliveryState(at: .now) == .expired {
                failure = "The expired message is still in the list. Try removing it again."
            } else {
                failure = "The message may still send. Try cancelling it again now."
            }
        }
    }
}
