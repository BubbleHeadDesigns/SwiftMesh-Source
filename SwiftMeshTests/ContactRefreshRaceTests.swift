import Foundation
import MeshCore
import SwiftData
import Testing
@testable import SwiftMesh

@MainActor
struct ContactRefreshRaceTests {
    @Test func liveInsertWinsIdentityDuringRefresh() throws {
        let container = try ModelContainer(for: PersistedContact.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let service = ContactSyncService(modelContext: context)
        let key = Data(repeating: 0xab, count: 32)
        let contact = MeshContact(id: key.hexString, publicKey: key, type: .repeater, flags: [],
            outPathLength: 0, outPath: Data(), advertisedName: "Test", lastAdvertisement: .now,
            latitude: 0, longitude: 0, lastModified: .now)
        var staleIndex: [String: PersistedContact] = [:]
        var live: [String: PersistedContact] = [:]
        try service.upsert(contact, deviceProfileID: "a", existingContacts: &live)
        let first = try #require(live.values.first)
        first.notes = "local"
        try service.upsert(contact, deviceProfileID: "a", existingContacts: &staleIndex)
        #expect(staleIndex.values.first === first)
        #expect(context.insertedModelsArray.count == 1)
        try context.save()
        staleIndex.removeAll()
        try service.upsert(contact, deviceProfileID: "a", existingContacts: &staleIndex)
        #expect(staleIndex.values.first === first)
        #expect(first.notes == "local")
        #expect(context.insertedModelsArray.isEmpty)
        staleIndex.removeAll()
        try service.upsert(contact, deviceProfileID: "b", existingContacts: &staleIndex)
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<PersistedContact>()) == 2)
    }
}
