//
//  HostileInputTests.swift
//  SwiftMeshTests
//
//  Files and URLs that come from someone else: rosters, backups and
//  custom map tile templates. Each must be refused or sanitized, never
//  crash and never write more than it claims.
//

import Testing
import Foundation
import SwiftData
@testable import SwiftMesh

@Suite("Roster import with untrusted files")
@MainActor
struct RosterHostileInputTests {
    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer(
            for: PersistedContact.self, PersistedChannel.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        return ModelContext(container)
    }

    private func roster(version: Int = 1, contacts: String, channels: String) -> Data {
        Data("""
        {
          "version": \(version),
          "createdAt": "2026-01-01T00:00:00Z",
          "companionName": "Field Kit",
          "contacts": [\(contacts)],
          "channels": [\(channels)]
        }
        """.utf8)
    }

    private func contact(key: String, name: String = "Node") -> String {
        """
        {"publicKeyHex": "\(key)", "typeRawValue": 1, "advertisedName": "\(name)",
         "lastAdvertisement": "2026-01-01T00:00:00Z", "lastModified": "2026-01-01T00:00:00Z",
         "latitude": 0, "longitude": 0, "outPathLength": 255, "outPathHex": ""}
        """
    }

    @Test("garbage bytes are refused")
    func garbageIsRefused() throws {
        let context = try makeContext()
        #expect(throws: (any Error).self) {
            try RosterTransferService.preview(Data([0xFF, 0x00, 0x7B]), into: "p", context: context)
        }
    }

    @Test("an oversized file is refused before decoding")
    func oversizedIsRefused() throws {
        let context = try makeContext()
        let huge = Data(repeating: 0x20, count: 5_000_001)
        #expect(throws: (any Error).self) {
            try RosterTransferService.preview(huge, into: "p", context: context)
        }
    }

    @Test("an unknown roster version is refused")
    func unknownVersionIsRefused() throws {
        let context = try makeContext()
        let data = roster(version: 99, contacts: "", channels: "")
        #expect(throws: (any Error).self) {
            try RosterTransferService.preview(data, into: "p", context: context)
        }
    }

    @Test("malformed keys and short channel secrets are skipped, valid entries counted")
    func malformedEntriesAreSkipped() throws {
        let context = try makeContext()
        let validKey = String(repeating: "ab", count: 32)
        let data = roster(
            contacts: [
                contact(key: validKey),
                contact(key: "abcd"),                                   // too short
                contact(key: String(repeating: "zz", count: 32)),       // not hex
                contact(key: validKey.uppercased())                     // duplicate of the first
            ].joined(separator: ","),
            channels: """
            {"index": 1, "name": "Short", "secretHex": "0102"},
            {"index": 2, "name": "Team", "secretHex": "\(String(repeating: "11", count: 16))"}
            """
        )
        let preview = try RosterTransferService.preview(data, into: "p", context: context)
        #expect(preview.newContacts == 1)
        #expect(preview.invalidContactsSkipped == 2)
        #expect(preview.existingContactsSkipped == 1)
        #expect(preview.newChannels == 1)
    }
}

@Suite("Backup summary with untrusted files")
@MainActor
struct BackupHostileInputTests {
    @Test("Restoring replaces pending sends, including when a legacy backup has no schedule")
    func restoresScheduledMessages() throws {
        let schema = Schema([DeviceProfile.self, PersistedContact.self, PersistedMessage.self, MessageReaction.self,
                             PersistedChannel.self, ChannelSenderFilter.self, ChannelSenderWatch.self, MutedPeer.self,
                             ConversationFlag.self, ScheduledMessage.self, MECPIncident.self, PersistedRxLogEntry.self,
                             MapWaypoint.self, LocationTrackPoint.self, HeatmapSample.self, ContactGroup.self])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        let id = UUID()
        context.insert(ScheduledMessage(id: id, deviceProfileID: "radio", threadID: "channel:2", text: "Check in", scheduledAt: date))
        try context.save()
        let message = PersistedMessage(deviceProfileID: "radio", kind: .channel, channelIndex: 2,
                                       text: "History", senderTimestamp: date, isOutgoing: false)
        context.insert(message)
        try context.save()
        #expect(throws: CocoaError.self) {
            try AppBackupService.withRestoreContext(in: container) { isolated in
                try AppBackupService.deleteForRestore(ScheduledMessage.self, in: isolated)
                try AppBackupService.deleteForRestore(PersistedMessage.self, in: isolated)
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<PersistedMessage>()) == 1)
        #expect(try ModelContext(container).fetch(FetchDescriptor<ScheduledMessage>()).map(\.id) == [id])
        let backup = try AppBackupService.makeDocument(from: context)
        var contents = try #require(JSONSerialization.jsonObject(with: backup.data) as? [String: Any])
        contents.removeValue(forKey: "settings") // Keep the test isolated from user preferences.
        context.insert(ScheduledMessage(deviceProfileID: "radio", threadID: "channel:1", text: "Later edit", scheduledAt: date))
        try context.save()
        try AppBackupService.restore(JSONSerialization.data(withJSONObject: contents), into: context)
        let fresh = ModelContext(container)
        let restored = try fresh.fetch(FetchDescriptor<ScheduledMessage>())
        #expect(restored.first?.deliveryState(at: date) == .restored)
        #expect(try ScheduledMessage.due(in: fresh, profile: "radio", at: date).isEmpty)
        #expect(!ScheduledMessageQueue(container: container).stillPending(
            id: id, profile: "radio", threadID: "channel:2", fingerprint: nil, at: date))
        #expect(restored.map(\.id) == [id])
        #expect(restored.first?.text == "Check in")
        #expect(restored.first?.scheduledAt == date)
        #expect(restored.first?.threadID == "channel:2")
        contents.removeValue(forKey: "scheduledMessages")
        contents["version"] = 7
        try AppBackupService.restore(JSONSerialization.data(withJSONObject: contents), into: context)
        #expect(try context.fetchCount(FetchDescriptor<ScheduledMessage>()) == 0)
    }

    @Test("garbage and empty data are refused")
    func garbageIsRefused() {
        #expect(throws: (any Error).self) { try AppBackupService.summary(for: Data()) }
        #expect(throws: (any Error).self) { try AppBackupService.summary(for: Data("not a backup".utf8)) }
        #expect(throws: (any Error).self) { try AppBackupService.summary(for: Data("{}".utf8)) }
    }
}

@Suite("Incoming message persistence")
@MainActor
struct IncomingMessagePersistenceTests {
    @Test("A failed incoming save retries without another message and clears the warning")
    func retriesSave() async throws {
        let container = try ModelContainer(for: PersistedMessage.self, MessageReaction.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        var attempts = 0
        let center = MessagingCenter(modelContext: container.mainContext, saveIncomingChanges: { _ in
            attempts += 1
            if attempts == 1 { throw CocoaError(.fileWriteOutOfSpace) }
        })
        var failures: [Bool] = []
        center.onMessageSaveFailureChanged = { failures.append($0) }
        center.persistIncoming()
        #expect(failures == [true])
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while attempts < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(attempts == 2)
        #expect(failures == [true, false])
    }
}

@Suite("Custom tile source validation")
@MainActor
struct CustomTileSourceValidationTests {
    private func validate(_ url: String) -> CustomTileSourceStore.ValidationError? {
        CustomTileSourceStore.validate(name: "Test", urlTemplate: url)
    }

    @Test("a normal HTTPS XYZ template is accepted")
    func acceptsNormalTemplate() {
        #expect(validate("https://tiles.example.org/{z}/{x}/{y}.png") == nil)
        #expect(validate("https://tiles.example.org/{z}/{x}/{y}@{scale}x.png") == nil)
    }

    @Test("plain HTTP is refused")
    func refusesHTTP() {
        #expect(validate("http://tiles.example.org/{z}/{x}/{y}.png") == .notHTTPS)
    }

    @Test("missing placeholders are refused")
    func refusesMissingPlaceholders() {
        #expect(validate("https://tiles.example.org/{z}/{x}.png") == .missingPlaceholders)
    }

    @Test("subdomain and other unknown placeholders are refused")
    func refusesUnknownPlaceholders() {
        #expect(validate("https://{s}.tiles.example.org/{z}/{x}/{y}.png") == .unsupportedPlaceholder)
    }

    @Test("spaces and an empty host are refused")
    func refusesMalformedURL() {
        #expect(validate("https://tiles example.org/{z}/{x}/{y}.png") == .invalidURL)
        #expect(validate("https:///{z}/{x}/{y}.png") == .invalidURL)
    }

    @Test("an empty name is refused")
    func refusesEmptyName() {
        #expect(CustomTileSourceStore.validate(name: "  ", urlTemplate: "https://a.example/{z}/{x}/{y}") == .emptyName)
    }
}
