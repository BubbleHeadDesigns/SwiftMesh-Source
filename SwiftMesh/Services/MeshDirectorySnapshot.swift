//
//  MeshDirectorySnapshot.swift
//  SwiftMesh
//
//  App-Group-shared directory of contact and channel names, so Siri and the
//  Shortcuts app can resolve "Bob" or "the Ops channel" to a real recipient
//  instead of requiring a pasted public-key hex or channel index. Same
//  rationale as WidgetSnapshot.swift's DeviceWidgetSnapshot: an App Intent's
//  entity-resolution query can run before SwiftMesh is foregrounded, so it
//  reads this pre-serialized snapshot rather than opening SwiftData
//  directly. Written by DeviceHub.refreshMeshDirectory(modelContext:)
//  whenever refreshStatusSurfaces runs (connection lifecycle events).
//

import Foundation

public struct MeshContactDirectoryEntry: Codable, Identifiable, Sendable, Hashable {
    public var id: String { "\(profileID)|\(publicKeyHex)" }
    public let profileID: String
    public let deviceDisplayName: String
    public let publicKeyHex: String
    public let name: String
    public let typeRawValue: UInt8

    public init(profileID: String, deviceDisplayName: String, publicKeyHex: String, name: String, typeRawValue: UInt8) {
        self.profileID = profileID
        self.deviceDisplayName = deviceDisplayName
        self.publicKeyHex = publicKeyHex
        self.name = name
        self.typeRawValue = typeRawValue
    }
}

public struct MeshChannelDirectoryEntry: Codable, Identifiable, Sendable, Hashable {
    public var id: String { "\(profileID)|\(index)" }
    public let profileID: String
    public let deviceDisplayName: String
    public let index: UInt8
    public let name: String

    public init(profileID: String, deviceDisplayName: String, index: UInt8, name: String) {
        self.profileID = profileID
        self.deviceDisplayName = deviceDisplayName
        self.index = index
        self.name = name
    }
}

public enum MeshDirectoryStore {
    private static let contactsFileName = "mesh-directory-contacts.json"
    private static let channelsFileName = "mesh-directory-channels.json"

    /// App Group container, or the Mac's Application Support fallback (see
    /// WidgetSnapshotStore.sharedContainerURL).
    private static var containerURL: URL? { WidgetSnapshotStore.sharedContainerURL }

    /// In-process copies, so Shortcuts can list contacts and channels on the
    /// Mac, which has no App Group container to write the files to.
    private static let liveContacts = LockedValue<[MeshContactDirectoryEntry]>()
    private static let liveChannels = LockedValue<[MeshChannelDirectoryEntry]>()

    public static func saveContacts(_ entries: [MeshContactDirectoryEntry]) {
        liveContacts.value = entries
        guard let dir = containerURL, let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: dir.appendingPathComponent(contactsFileName), options: .atomic)
    }

    public static func loadContacts() -> [MeshContactDirectoryEntry] {
        if let live = liveContacts.value { return live }
        guard let dir = containerURL, let data = try? Data(contentsOf: dir.appendingPathComponent(contactsFileName)) else { return [] }
        return (try? JSONDecoder().decode([MeshContactDirectoryEntry].self, from: data)) ?? []
    }

    public static func saveChannels(_ entries: [MeshChannelDirectoryEntry]) {
        liveChannels.value = entries
        guard let dir = containerURL, let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: dir.appendingPathComponent(channelsFileName), options: .atomic)
    }

    public static func loadChannels() -> [MeshChannelDirectoryEntry] {
        if let live = liveChannels.value { return live }
        guard let dir = containerURL, let data = try? Data(contentsOf: dir.appendingPathComponent(channelsFileName)) else { return [] }
        return (try? JSONDecoder().decode([MeshChannelDirectoryEntry].self, from: data)) ?? []
    }
}
