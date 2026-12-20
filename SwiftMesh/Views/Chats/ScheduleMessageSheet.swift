//
//  ScheduleMessageSheet.swift
//  SwiftMesh
//
//  Chat Composer > Schedule Send — presets or a custom time, matching
//  mesh-client's scheduled-send options. The caller owns actually creating
//  the ScheduledMessage row; this just picks a time and hands it back.
//

import SwiftUI

struct ScheduleMessageSheet: View {
    let text: String
    let onSchedule: (Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var customDate = Date.now.addingTimeInterval(3600)
    @State private var showingCustomPicker = false

    private var tomorrowAt9AM: Date {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: .now) ?? .now
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(text).font(.body).foregroundStyle(.secondary).lineLimit(3)
                }
                Section {
                    Button("In 15 Minutes") { schedule(Date.now.addingTimeInterval(15 * 60)) }
                    Button("In 1 Hour") { schedule(Date.now.addingTimeInterval(3600)) }
                    Button("Tomorrow at 9:00 AM") { schedule(tomorrowAt9AM) }
                    if showingCustomPicker {
                        DatePicker("Custom Time", selection: $customDate, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                        Button("Schedule for This Time") { schedule(customDate) }
                    } else {
                        Button("Choose Custom Time…") { showingCustomPicker = true }
                    }
                } header: {
                    Text("Send At")
                } footer: {
                    Text("Sent only while SwiftMesh is running and the node is connected — this isn't a server-side delivery, just a local timer.")
                        .font(.caption2)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Schedule Send")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
    }

    private func schedule(_ date: Date) {
        onSchedule(date)
        dismiss()
    }
}
