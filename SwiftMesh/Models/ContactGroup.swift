//
//  ContactGroup.swift
//  SwiftMesh
//
//  A local, named set of contacts (a team, a club, "my repeaters") for
//  filtering the contacts list. Local-only: MeshCore has no group concept.
//  Members are stored by public key, so a group survives a contact being
//  removed from the node and re-added when it advertises again.
//

import Foundation
import SwiftData

@Model
public final class ContactGroup {
    @Attribute(.unique) public var id: UUID
    public var deviceProfileID: String
    public var name: String
    /// Comma-separated lowercase public-key hex. Small, never queried on.
    public var memberKeysStorage: String
    public var createdAt: Date

    public init(id: UUID = UUID(), deviceProfileID: String, name: String, memberKeys: [String] = [], createdAt: Date = .now) {
        self.id = id
        self.deviceProfileID = deviceProfileID
        self.name = name
        self.memberKeysStorage = memberKeys.map { $0.lowercased() }.joined(separator: ",")
        self.createdAt = createdAt
    }

    public var memberKeys: Set<String> {
        get { Set(memberKeysStorage.split(separator: ",").map(String.init)) }
        set { memberKeysStorage = newValue.sorted().joined(separator: ",") }
    }

    public func contains(_ contact: PersistedContact) -> Bool {
        memberKeys.contains(contact.publicKeyHex.lowercased())
    }

    public func setMember(_ contact: PersistedContact, _ isMember: Bool) {
        var keys = memberKeys
        if isMember { keys.insert(contact.publicKeyHex.lowercased()) } else { keys.remove(contact.publicKeyHex.lowercased()) }
        memberKeys = keys
    }
}
