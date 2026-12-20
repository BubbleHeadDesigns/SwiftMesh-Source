//
//  SwiftMeshCommands.swift
//  SwiftMesh
//
//  macOS menu-bar keyboard shortcuts (Must: "Keyboard shortcuts"). Posts
//  notifications rather than reaching into view state directly, since
//  Commands are constructed outside any particular window's view hierarchy.
//

import SwiftUI

extension Notification.Name {
    static let swiftMeshNewChat = Notification.Name("swiftMeshNewChat")
    static let swiftMeshAddDevice = Notification.Name("swiftMeshAddDevice")
    static let swiftMeshAddWiFiDevice = Notification.Name("swiftMeshAddWiFiDevice")
    static let swiftMeshConnectSelectedDevice = Notification.Name("swiftMeshConnectSelectedDevice")
    static let swiftMeshDisconnectSelectedDevice = Notification.Name("swiftMeshDisconnectSelectedDevice")
    static let swiftMeshFocusSearch = Notification.Name("swiftMeshFocusSearch")
    static let swiftMeshOpenThread = Notification.Name("swiftMeshOpenThread")
    static let swiftMeshNavigateToThread = Notification.Name("swiftMeshNavigateToThread")
}

struct SwiftMeshCommands: Commands {
    var body: some Commands {
        // Replaces File > New Window rather than sitting after it. Both used
        // Cmd-N, and every window shares one DeviceHub, so a second window
        // added nothing but confusion (and, before DeviceHub.launch() was
        // made run-once, duplicated every device). Same layout as Messages.
        CommandGroup(replacing: .newItem) {
            Button("New Chat") {
                NotificationCenter.default.post(name: .swiftMeshNewChat, object: nil)
            }
            .keyboardShortcut("n", modifiers: [.command])

            Button("Add Device…") {
                NotificationCenter.default.post(name: .swiftMeshAddDevice, object: nil)
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Button("Add Wi-Fi Device…") {
                NotificationCenter.default.post(name: .swiftMeshAddWiFiDevice, object: nil)
            }
        }
        // View > Chats (⌘1) … Diagnostics (⌘6), in the order of the sidebar
        // (Settings > Appearance > Tab Order), like Mail's and Xcode's
        // section shortcuts.
        CommandGroup(before: .sidebar) {
            SectionCommands()
            Divider()
        }
        CommandMenu("Device") {
            Button("Connect") {
                NotificationCenter.default.post(name: .swiftMeshConnectSelectedDevice, object: nil)
            }
            .keyboardShortcut("k", modifiers: [.command])
            Button("Disconnect") {
                NotificationCenter.default.post(name: .swiftMeshDisconnectSelectedDevice, object: nil)
            }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            Divider()
            Button("Send Advert") {
                NotificationCenter.default.post(name: .swiftMeshWidgetSendAdvertisement, object: nil)
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
        }
        CommandGroup(after: .textEditing) {
            Button("Find") {
                NotificationCenter.default.post(name: .swiftMeshFocusSearch, object: nil)
            }
            .keyboardShortcut("f", modifiers: [.command])
        }
    }
}

/// ⌘1…⌘6 for the workspace sections, following the user's tab order.
private struct SectionCommands: View {
    @AppStorage(WorkspaceTab.orderKey) private var tabOrderRaw = ""

    var body: some View {
        let tabs = WorkspaceTab.order(from: tabOrderRaw)
        ForEach(Array(tabs.enumerated()), id: \.element) { index, tab in
            if index < 9 {
                Button(LocalizedStringKey(tab.title)) { WorkspaceNavigation.show(tab) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.command])
            }
        }
    }
}
