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
    let onSchedule: (Date) throws -> Void
    @State private var failure: LocalizedStringKey?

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
                    Text("SwiftMesh can start sending up to one hour after the scheduled time while running and connected to this radio. After that, the message expires and stays in Scheduled for review.")
                        .font(.caption2)
                }
            }
            .formStyle(.grouped)
            .alert("Message not scheduled", isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) {
                Button("OK") { failure = nil }
            } message: {
                if let failure { Text(failure) }
            }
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
        do {
            try onSchedule(date)
            dismiss()
        } catch ScheduledMessageQueue.QueueError.unknownChannel {
            failure = "Refresh this channel before scheduling. Your draft is still available."
        } catch ScheduledMessageQueue.QueueError.timePassed {
            failure = "That time has passed. Choose a future time."
        } catch {
            failure = "Couldn’t save the schedule. Your draft is still available. Try again or cancel to return to the chat."
        }
    }
}
