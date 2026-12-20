//
//  CannedMessagesManageView.swift
//  SwiftMesh
//
//  Add, reorder, and remove the canned messages offered in the chat
//  composer (CannedMessageStore). Reachable from both the composer's own
//  quick-pick menu and Settings, so the list can be groomed without
//  needing to be mid-conversation.
//

import SwiftUI

struct CannedMessagesManageView: View {
    @Environment(\.dismiss) private var dismiss
    private var store: CannedMessageStore { CannedMessageStore.shared }

    @State private var newMessageText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("New canned message", text: $newMessageText, axis: .vertical)
                        .lineLimit(1...3)
                    Button("Add") {
                        store.add(newMessageText)
                        newMessageText = ""
                    }
                    .disabled(newMessageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Section("Your Canned Messages") {
                    if store.messages.isEmpty {
                        Text("No canned messages yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.messages, id: \.self) { message in
                            Text(message)
                        }
                        .onDelete { store.remove(at: $0) }
                        .onMove { store.move(from: $0, to: $1) }
                    }
                }
            }
            .navigationTitle("Canned Messages")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                #if os(iOS)
                if !store.messages.isEmpty {
                    ToolbarItem(placement: .primaryAction) { EditButton() }
                }
                #endif
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }
}
