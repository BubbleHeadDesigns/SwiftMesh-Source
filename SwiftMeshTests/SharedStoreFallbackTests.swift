//
//  SharedStoreFallbackTests.swift
//  SwiftMeshTests
//
//  The files Siri and Shortcuts read when the app isn't running must have
//  somewhere to live on the Mac, which has no App Group container. (On the
//  Mac test host this exercises the Application Support fallback; on iOS
//  the App Group.)
//

import Foundation
import Testing
@testable import SwiftMesh

@Suite("Shared store location")
struct SharedStoreFallbackTests {
    @Test("Snapshots and the Siri directory round-trip through disk")
    func roundTrip() {
        #expect(WidgetSnapshotStore.sharedContainerURL != nil)

        let savedChannels = MeshDirectoryStore.loadChannels()
        let savedSnapshots = WidgetSnapshotStore.load()
        defer {
            MeshDirectoryStore.saveChannels(savedChannels)
            WidgetSnapshotStore.save(savedSnapshots)
        }

        let channel = MeshChannelDirectoryEntry(profileID: "P-test", deviceDisplayName: "Test Radio", index: 7, name: "#roundtrip")
        MeshDirectoryStore.saveChannels([channel])
        #expect(MeshDirectoryStore.loadChannels() == [channel])

        let snapshot = DeviceWidgetSnapshot(
            profileID: "P-test", displayName: "Test Radio", isConnected: false,
            unreadCount: 0, lastMessagePreview: nil, updatedAt: .now, snapshotAt: .now
        )
        WidgetSnapshotStore.save([snapshot])
        #expect(WidgetSnapshotStore.load().map(\.profileID) == ["P-test"])
    }
}
