//
//  WorkspaceDetailPanes.swift
//  SwiftMesh
//
//  The third column of the iPad / unfolded iPhone Duo layout. With Chats
//  or Contacts selected, RootView uses a three-column split: the sidebar,
//  the list, and what's open from it, each column with its own title bar.
//  (Two navigation stacks side by side in one column merged into a single
//  bar, so the open conversation lost its title; checked on the iPad
//  simulator.) The list writes what's open into `WorkspaceDetailSelection`
//  and the panes here show it.
//

import SwiftUI

/// What the Chats or Contacts list has open, for the detail column.
@MainActor
@Observable
final class WorkspaceDetailSelection {
    var conversation: ConversationSummary?
    /// A chat just started from New Direct Message.
    var newChatContact: PersistedContact?
    var contactDetails: PersistedContact?
    var contactChat: PersistedContact?
}

extension EnvironmentValues {
    /// Set by RootView in the three-column layout; the list views then
    /// show only the list and hand selections to it instead of opening
    /// sheets.
    @Entry var workspaceDetailSelection: WorkspaceDetailSelection? = nil
    /// True inside the panes below, so a chat or contact screen shows as
    /// a plain page there. Their own size-class check can't tell: a
    /// split-view column reports its own size class, and a regular one
    /// made them wrap themselves as a sheet with a Done button.
    @Entry var isInDetailColumn = false
}

/// The open conversation, beside the Chats list.
struct ConversationDetailPane: View {
    let connection: DeviceConnection
    let services: DeviceServices
    let selection: WorkspaceDetailSelection

    var body: some View {
        NavigationStack {
            Group {
            if let contact = selection.newChatContact {
                ChatDetailView(connection: connection, services: services, thread: .direct(contact: contact, peerHex: contact.publicKeyHex))
                    .id("new:\(contact.publicKeyHex)")
            } else if let summary = selection.conversation {
                Group {
                    switch summary.target {
                    case let .direct(contact, peerHex):
                        ChatDetailView(connection: connection, services: services, thread: .direct(contact: contact, peerHex: peerHex))
                    case let .room(contact, roomHex):
                        ChatDetailView(connection: connection, services: services, thread: .room(contact: contact, roomHex: roomHex))
                    case let .channel(channel):
                        ChatDetailView(connection: connection, services: services, thread: .channel(channel))
                    }
                }
                // A fresh view per conversation, so one chat's draft and
                // scroll position don't carry into the next.
                .id(summary.threadID)
            } else {
                ContentUnavailableView(
                    "Select a conversation",
                    systemImage: "bubble.left.and.bubble.right",
                    description: Text("Choose a chat to read messages or compose a new one.")
                )
            }
            }
            .environment(\.isInDetailColumn, true)
        }
    }
}

/// The selected contact (or a chat with it), beside the Contacts list.
struct ContactDetailPane: View {
    let connection: DeviceConnection
    let services: DeviceServices
    let selection: WorkspaceDetailSelection

    var body: some View {
        NavigationStack {
            Group {
            if let contact = selection.contactChat {
                ChatDetailView(connection: connection, services: services, thread: .direct(contact: contact, peerHex: contact.publicKeyHex))
                    .id("chat:\(contact.id)")
            } else if let contact = selection.contactDetails {
                ContactDetailView(connection: connection, services: services, contact: contact)
                    .id("contact:\(contact.id)")
            } else {
                ContentUnavailableView(
                    "Select a contact",
                    systemImage: "person.crop.circle",
                    description: Text("Choose a contact to start a chat or manage its mesh settings.")
                )
            }
            }
            .environment(\.isInDetailColumn, true)
        }
    }
}
