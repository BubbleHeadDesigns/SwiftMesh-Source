//
//  WorkspaceNavigation.swift
//  SwiftMesh
//
//  Lets one workspace screen send the person to another — the Dashboard's
//  cards open Contacts, the Map, Device, or a particular chat.
//

import Foundation

extension Notification.Name {
    /// Object: the `WorkspaceTab` to show.
    static let swiftMeshSelectWorkspaceTab = Notification.Name("swiftMeshSelectWorkspaceTab")
}

@MainActor
enum WorkspaceNavigation {
    /// Chat to open once Chats has loaded, by device profile ID. The Chats
    /// screen is only built while its tab is showing, so a request made from
    /// another tab would otherwise arrive before anything is listening.
    private static var pendingThreadIDs: [String: String] = [:]

    static func show(_ tab: WorkspaceTab) {
        NotificationCenter.default.post(name: .swiftMeshSelectWorkspaceTab, object: tab)
    }

    static func openThread(_ threadID: String, deviceProfileID: String) {
        pendingThreadIDs[deviceProfileID] = threadID
        show(.chats)
    }

    /// The chat waiting to be opened for this device, if any; clears it.
    static func takePendingThread(for deviceProfileID: String) -> String? {
        pendingThreadIDs.removeValue(forKey: deviceProfileID)
    }
}
