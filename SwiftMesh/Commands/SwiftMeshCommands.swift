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
        }
        CommandGroup(after: .textEditing) {
            Button("Find") {
                NotificationCenter.default.post(name: .swiftMeshFocusSearch, object: nil)
            }
            .keyboardShortcut("f", modifiers: [.command])
        }
    }
}
