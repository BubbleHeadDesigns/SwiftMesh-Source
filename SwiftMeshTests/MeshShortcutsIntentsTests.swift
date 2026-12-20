//
//  MeshShortcutsIntentsTests.swift
//  SwiftMeshTests
//
//  The Shortcuts conversation entity: which message thread it reads and
//  sends to, and how a typed or spoken name finds it.
//

import Testing
import MeshCore
@testable import SwiftMesh

@Suite("Shortcuts conversation entity")
struct MeshShortcutsIntentsTests {
    private let channel = MeshChannelDirectoryEntry(profileID: "P1", deviceDisplayName: "Base", index: 3, name: "#weather")
    private let person = MeshContactDirectoryEntry(
        profileID: "P1", deviceDisplayName: "Base", publicKeyHex: "abcd", name: "Summit",
        typeRawValue: ContactType.chat.rawValue
    )
    private let room = MeshContactDirectoryEntry(
        profileID: "P1", deviceDisplayName: "Base", publicKeyHex: "ef01", name: "Club Room",
        typeRawValue: ContactType.room.rawValue
    )

    @Test("Each kind maps to the thread the app stores its messages under")
    func threadIDs() {
        #expect(MeshConversationEntity(channel: channel).threadID == "channel:3")
        #expect(MeshConversationEntity(contact: person).threadID == "direct:abcd")
        #expect(MeshConversationEntity(contact: room).threadID == "room:ef01")
    }

    @Test("Ids carry the device, so the same channel on two radios stays distinct")
    func idsIncludeDevice() {
        let other = MeshChannelDirectoryEntry(profileID: "P2", deviceDisplayName: "Truck", index: 3, name: "#weather")
        #expect(MeshConversationEntity(channel: channel).id != MeshConversationEntity(channel: other).id)
        #expect(MeshConversationEntity(contact: person).id == "contact|P1|abcd")
    }

    @Test("A name without the # still finds the channel")
    func matchingIgnoresHash() async throws {
        // The store is process-wide (and backed by the App Group where
        // there is one): put back what was there.
        let savedChannels = MeshDirectoryStore.loadChannels()
        let savedContacts = MeshDirectoryStore.loadContacts()
        defer {
            MeshDirectoryStore.saveChannels(savedChannels)
            MeshDirectoryStore.saveContacts(savedContacts)
        }
        MeshDirectoryStore.saveChannels([channel])
        MeshDirectoryStore.saveContacts([person, room])
        let query = MeshConversationEntityQuery()
        #expect(try await query.entities(matching: "weather").map(\.id) == ["channel|P1|3"])
        #expect(try await query.entities(matching: "#Weather").map(\.id) == ["channel|P1|3"])
        #expect(try await query.entities(matching: "summ").map(\.id) == ["contact|P1|abcd"])
        #expect(try await query.entities(matching: "  ").isEmpty)
    }
}
