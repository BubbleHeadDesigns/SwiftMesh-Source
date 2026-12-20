//
//  LiveStatusSnapshots.swift
//  SwiftMesh
//
//  In-process copy of the latest per-device status snapshots, updated by
//  DeviceHub whenever status surfaces refresh. Siri intents and the mesh
//  log analyzer run inside the app process, so they read this first and
//  only fall back to the App Group file (written on iOS only) when the
//  app was launched just to answer the intent.
//

import Foundation

enum LiveStatusSnapshots {
    private static let storage = LockedValue<[DeviceWidgetSnapshot]>()

    static func update(_ snapshots: [DeviceWidgetSnapshot]) {
        storage.value = snapshots
    }

    /// Live snapshots when the hub has published any, else the last file
    /// the app wrote. A file-only answer means this process hasn't
    /// published status yet (it was just launched), so nothing in it can
    /// actually be connected, whatever the file says.
    static func current() -> [DeviceWidgetSnapshot] {
        if let live = storage.value { return live }
        return WidgetSnapshotStore.load().map {
            $0.copy(isConnected: false, lastMessagePreview: $0.lastMessagePreview)
        }
    }
}
