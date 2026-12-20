//
//  StaleContactsView.swift
//  SwiftMesh
//
//  Find Stale Contacts: contacts whose last advertisement is older than a
//  chosen cutoff, so a full contact list can be cleaned up deliberately.
//  Kept contacts (the firmware's favourite flag) are listed but never
//  included in Remove All.
//

import SwiftUI
import SwiftData
import MeshCore

struct StaleContactsView: View {
    let connection: DeviceConnection
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var contacts: [PersistedContact]

    @State private var cutoffDays = 30
    @State private var confirmingRemoveAll = false
    @State private var isWorking = false
    @State private var statusText: String?

    private static let cutoffOptions = [7, 14, 30, 90, 180]

    init(connection: DeviceConnection) {
        self.connection = connection
        let profileID = connection.profileID
        _contacts = Query(
            filter: #Predicate<PersistedContact> { $0.deviceProfileID == profileID },
            sort: \.lastAdvertisement
        )
    }

    private var staleContacts: [PersistedContact] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -cutoffDays, to: .now) ?? .now
        // Hashtag rows are channel records, not nodes (see ContactsListView).
        return contacts.filter {
            $0.lastAdvertisement < cutoff
                && !$0.advertisedName.trimmingCharacters(in: .whitespaces).hasPrefix("#")
        }
    }

    private var removableContacts: [PersistedContact] {
        staleContacts.filter { !$0.isFavorite }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Not heard from in", selection: $cutoffDays) {
                        ForEach(Self.cutoffOptions, id: \.self) { days in
                            Text("\(days) days").tag(days)
                        }
                    }
                } footer: {
                    Text("Based on each contact's last advertisement. Kept contacts are never removed in bulk, and the node never overwrites them when its contact list is full.")
                }

                if let statusText {
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                }

                Section("\(staleContacts.count) stale") {
                    ForEach(staleContacts) { contact in
                        row(for: contact)
                    }
                }
            }
            .overlay {
                if staleContacts.isEmpty {
                    ContentUnavailableView(
                        "No Stale Contacts",
                        systemImage: "checkmark.circle",
                        description: Text("Every contact has been heard from in the last \(cutoffDays) days.")
                    )
                }
            }
            .navigationTitle("Stale Contacts")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Remove All", role: .destructive) { confirmingRemoveAll = true }
                        .disabled(removableContacts.isEmpty || isWorking)
                }
            }
            .confirmationDialog(
                "Remove \(removableContacts.count) contacts from the node?",
                isPresented: $confirmingRemoveAll,
                titleVisibility: .visible
            ) {
                Button("Remove \(removableContacts.count)", role: .destructive) {
                    Task { await removeAll() }
                }
            } message: {
                Text("Kept contacts are skipped. Removed contacts come back if they advertise again and auto-add is on.")
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }

    private func row(for contact: PersistedContact) -> some View {
        HStack {
            VStack(alignment: .leading) {
                HStack(spacing: 4) {
                    Text(contact.advertisedName)
                    if contact.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("Kept")
                    }
                }
                Text("Last heard \(contact.lastAdvertisement, format: .relative(presentation: .named))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .swipeActions(edge: .trailing) {
            if !contact.isFavorite {
                Button("Remove", role: .destructive) {
                    Task { await remove(contact) }
                }
            }
            Button(contact.isFavorite ? "Stop Keeping" : "Keep") {
                Task { await setKept(!contact.isFavorite, for: contact) }
            }
            .tint(.yellow)
        }
        .contextMenu {
            Button(contact.isFavorite ? "Stop Keeping" : "Keep", systemImage: contact.isFavorite ? "star.slash" : "star") {
                Task { await setKept(!contact.isFavorite, for: contact) }
            }
            if !contact.isFavorite {
                Button("Remove from Node", systemImage: "trash", role: .destructive) {
                    Task { await remove(contact) }
                }
            }
        }
    }

    private func setKept(_ kept: Bool, for contact: PersistedContact) async {
        statusText = await ContactActions.setKept(kept, for: contact, session: connection.currentSession, modelContext: modelContext)
    }

    private func remove(_ contact: PersistedContact) async {
        statusText = await ContactActions.remove(contact, session: connection.currentSession, modelContext: modelContext)
    }

    private func removeAll() async {
        isWorking = true
        defer { isWorking = false }
        let targets = removableContacts
        var removed = 0
        for contact in targets {
            if let error = await ContactActions.remove(contact, session: connection.currentSession, modelContext: modelContext) {
                statusText = "Removed \(removed) of \(targets.count). \(error)"
                return
            }
            removed += 1
        }
        statusText = "Removed \(removed) contacts."
    }
}
