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
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                ForEach(scheduledMessages) { scheduled in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(scheduled.text).lineLimit(2)
                        HStack {
                            Text(scheduled.scheduledAt, style: .relative)
                            Text("·")
                            Text(scheduled.scheduledAt, style: .time)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button("Cancel", role: .destructive) { cancel(scheduled) }
                    }
                }
            }
            .formStyle(.grouped)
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
        modelContext.delete(scheduled)
        try? modelContext.save()
    }
}
