//
//  MeshSiriEntities.swift
//  SwiftMesh
//
//  AppEntity types letting Siri/Shortcuts resolve a contact or channel by
//  name (e.g. "send a mesh message to Bob") instead of requiring a pasted
//  public-key hex or channel index. Backed by MeshDirectoryStore, not
//  SwiftData directly — see MeshDirectorySnapshot.swift for why.
//

#if canImport(AppIntents)
import AppIntents
import MeshCore

struct MeshContactEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mesh Contact"
    static let defaultQuery = MeshContactEntityQuery()

    let id: String
    let name: String
    let publicKeyHex: String
    let deviceDisplayName: String
    let typeRawValue: UInt8
    // Carried through so SendMeshDirectMessageIntent can require the
    // currently connected device to match the one this contact was
    // actually resolved from — the directory entry already has this,
    // dropping it here meant a Siri send after switching devices could
    // reach an unrelated contact that happens to share this public key
    // hex on the newly connected device.
    let profileID: String

    init(entry: MeshContactDirectoryEntry) {
        self.id = entry.id
        self.name = entry.name
        self.publicKeyHex = entry.publicKeyHex
        self.deviceDisplayName = entry.deviceDisplayName
        self.typeRawValue = entry.typeRawValue
        self.profileID = entry.profileID
    }

    private var kindLabel: String {
        switch ContactType(rawValue: typeRawValue) {
        case .repeater: "Repeater"
        case .room: "Room Server"
        default: "Contact"
        }
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(kindLabel) · \(deviceDisplayName)")
    }
}

struct MeshContactEntityQuery: EntityStringQuery {
    func entities(for identifiers: [MeshContactEntity.ID]) async throws -> [MeshContactEntity] {
        let ids = Set(identifiers)
        return MeshDirectoryStore.loadContacts()
            .filter { ids.contains($0.id) }
            .map(MeshContactEntity.init(entry:))
    }

    func entities(matching string: String) async throws -> [MeshContactEntity] {
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        return MeshDirectoryStore.loadContacts()
            .filter { $0.name.lowercased().contains(needle) }
            .map(MeshContactEntity.init(entry:))
    }

    func suggestedEntities() async throws -> [MeshContactEntity] {
        MeshDirectoryStore.loadContacts().map(MeshContactEntity.init(entry:))
    }
}

struct MeshChannelEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mesh Channel"
    static let defaultQuery = MeshChannelEntityQuery()

    let id: String
    let name: String
    let index: UInt8
    let deviceDisplayName: String
    // Same rationale as MeshContactEntity.profileID above.
    let profileID: String

    init(entry: MeshChannelDirectoryEntry) {
        self.id = entry.id
        self.name = entry.name
        self.index = entry.index
        self.deviceDisplayName = entry.deviceDisplayName
        self.profileID = entry.profileID
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(deviceDisplayName)")
    }
}

struct MeshChannelEntityQuery: EntityStringQuery {
    func entities(for identifiers: [MeshChannelEntity.ID]) async throws -> [MeshChannelEntity] {
        let ids = Set(identifiers)
        return MeshDirectoryStore.loadChannels()
            .filter { ids.contains($0.id) }
            .map(MeshChannelEntity.init(entry:))
    }

    func entities(matching string: String) async throws -> [MeshChannelEntity] {
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        return MeshDirectoryStore.loadChannels()
            .filter { $0.name.lowercased().contains(needle) }
            .map(MeshChannelEntity.init(entry:))
    }

    func suggestedEntities() async throws -> [MeshChannelEntity] {
        MeshDirectoryStore.loadChannels().map(MeshChannelEntity.init(entry:))
    }
}
#endif
