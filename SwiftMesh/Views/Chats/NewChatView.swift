//
//  NewChatView.swift
//  SwiftMesh
//

import SwiftUI
import SwiftData

struct NewChatView: View {
    let connection: DeviceConnection
    let services: DeviceServices
    let onSelect: (PersistedContact) -> Void
    @Environment(\.dismiss) private var dismiss
    @Query private var contacts: [PersistedContact]
    @State private var search = ""

    init(connection: DeviceConnection, services: DeviceServices, onSelect: @escaping (PersistedContact) -> Void) {
        self.connection = connection
        self.services = services
        self.onSelect = onSelect
        let profileID = connection.profileID
        _contacts = Query(
            // `== false`, not `!` — the negated-Bool predicate form has
            // been confirmed broken twice elsewhere in this app (see
            // ConnectionStatusBar's unread query comment).
            filter: #Predicate<PersistedContact> { $0.deviceProfileID == profileID && $0.isBlocked == false },
            sort: \.advertisedName
        )
    }

    private var filtered: [PersistedContact] {
        search.isEmpty ? contacts : contacts.filter { $0.advertisedName.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            List(filtered) { contact in
                Button {
                    onSelect(contact)
                    dismiss()
                } label: {
                    HStack {
                        Text(contact.advertisedName)
                        Spacer()
                        if contact.isFavorite {
                            Image(systemName: "star.fill")
                                .foregroundStyle(.yellow)
                                .accessibilityLabel("Favorite")
                        }
                    }
                }
            }
            .searchable(text: $search)
            .navigationTitle("New Message")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .overlay {
                if contacts.isEmpty {
                    ContentUnavailableView("No contacts yet", systemImage: "person.crop.circle.badge.questionmark")
                }
            }
        }
        #if os(macOS)
        // See DeviceScannerView: a List-rooted sheet with no explicit size
        // renders with ~zero height on macOS (confirmed live) instead of
        // sizing itself sensibly. Same fix here.
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }
}
