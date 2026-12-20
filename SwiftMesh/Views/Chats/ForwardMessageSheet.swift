//
//  ForwardMessageSheet.swift
//  SwiftMesh
//
//  "Forward" from a message's long-press menu: pick a channel, contact, or
//  room, adjust the text, and send it there. MeshCore has no forward
//  packet — this is just a new message carrying the old text, so the text
//  stays editable and goes through the same byte limits as the composer
//  (the "Fwd <name>:" attribution eats into a ~160-byte budget).
//

import SwiftUI
import SwiftData
import MeshCore

struct ForwardMessageSheet: View {
    let connection: DeviceConnection
    let services: DeviceServices
    @Environment(\.dismiss) private var dismiss
    @Query private var contacts: [PersistedContact]
    @Query private var channels: [PersistedChannel]
    @State private var text: String
    @State private var search = ""

    init(connection: DeviceConnection, services: DeviceServices, initialText: String) {
        self.connection = connection
        self.services = services
        _text = State(initialValue: initialText)
        let profileID = connection.profileID
        _contacts = Query(
            // `== false`, not `!` — see NewChatView.
            filter: #Predicate<PersistedContact> { $0.deviceProfileID == profileID && $0.isBlocked == false },
            sort: \.advertisedName
        )
        _channels = Query(filter: #Predicate<PersistedChannel> { $0.deviceProfileID == profileID }, sort: \.index)
    }

    private func matches(_ name: String) -> Bool {
        search.isEmpty || name.localizedCaseInsensitiveContains(search)
    }

    private var chatContacts: [PersistedContact] {
        contacts.filter { ContactType(rawValue: $0.typeRawValue) == .chat && matches($0.advertisedName) }
    }

    private var rooms: [PersistedContact] {
        contacts.filter { ContactType(rawValue: $0.typeRawValue) == .room && matches($0.advertisedName) }
    }

    private var namedChannels: [PersistedChannel] {
        channels.filter { !$0.name.isEmpty && matches($0.name) }
    }

    private var byteCount: Int { MeshMessageLimits.byteCount(for: text) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Message", text: $text, axis: .vertical)
                        .lineLimit(2...6)
                } header: {
                    Text("Message")
                } footer: {
                    Text("\(byteCount) of \(MeshMessageLimits.maxTextBytes) bytes. Channels also spend some of that on your node's name.")
                        .foregroundStyle(byteCount > MeshMessageLimits.maxTextBytes ? Color.accessibleError : .secondary)
                }
                if !namedChannels.isEmpty {
                    Section("Channels") {
                        ForEach(namedChannels) { channel in
                            destinationButton(channel.name, systemImage: "number") {
                                services.messaging.sendChannel(text: text, channelIndex: channel.index)
                            }
                        }
                    }
                }
                if !chatContacts.isEmpty {
                    Section("Contacts") {
                        ForEach(chatContacts) { contact in
                            destinationButton(contact.advertisedName, systemImage: "person") {
                                services.messaging.sendDirect(text: text, toContact: contact)
                            }
                        }
                    }
                }
                if !rooms.isEmpty {
                    Section("Room Servers") {
                        ForEach(rooms) { room in
                            destinationButton(room.advertisedName, systemImage: "person.3") {
                                services.messaging.sendRoom(text: text, toRoom: room)
                            }
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "Search conversations")
            .navigationTitle("Forward")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        #if os(macOS)
        // See NewChatView: a List-rooted sheet needs an explicit size on macOS.
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }

    private func destinationButton(_ name: String, systemImage: String, send: @escaping () -> PersistedMessage?) -> some View {
        Button {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            text = trimmed
            if send() != nil {
                ActionToastCenter.shared.show("Forwarded to \(name)")
                dismiss()
            } else {
                // Same reasons the composer refuses a send: disconnected,
                // or the text is over this destination's byte budget.
                ActionToastCenter.shared.show("Not forwarded: the device isn't connected or the message is too long for \(name).")
            }
        } label: {
            Label(name, systemImage: systemImage)
        }
        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
