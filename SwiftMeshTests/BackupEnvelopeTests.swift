import Foundation
import Testing
import SwiftData
@testable import SwiftMesh

@Suite("Password-protected backups")
struct BackupEnvelopeTests {
    @Test func roundTrip() throws {
        let input = Data(#"{"secretHex":"synthetic secret","version":8}"#.utf8)
        #expect(!BackupEnvelope.isEncrypted(input))
        let first = try BackupEnvelope.seal(input, password: "café 🔐 sample")
        let second = try BackupEnvelope.seal(input, password: "café 🔐 sample")
        #expect(first != second)
        #expect(BackupEnvelope.isEncrypted(first))
        #expect(first.range(of: Data("synthetic secret".utf8)) == nil)
        #expect(try BackupEnvelope.open(first, password: "cafe\u{301} 🔐 sample") == input)
        #expect(throws: BackupEnvelope.Failure.invalid) {
            try BackupEnvelope.open(first, password: "another password")
        }
    }

    @Test func rejectsDamageAndEmptyPasswords() throws {
        #expect(throws: BackupEnvelope.Failure.emptyPassword) {
            try BackupEnvelope.seal(Data(), password: "")
        }
        let file = try BackupEnvelope.seal(Data(repeating: 7, count: 128), password: "example passphrase")
        for index in [9, 25, 40, file.count - 1] {
            var damaged = file
            damaged[index] ^= 1
            #expect(throws: BackupEnvelope.Failure.invalid) {
                try BackupEnvelope.open(damaged, password: "example passphrase")
            }
        }
        #expect(throws: BackupEnvelope.Failure.invalid) {
            try BackupEnvelope.open(file.prefix(30), password: "example passphrase")
        }
        var future = file
        future[8] = 2
        #expect(throws: BackupEnvelope.Failure.unsupported) {
            try BackupEnvelope.open(future, password: "example passphrase")
        }
    }

    @MainActor private func fixtureContainer() throws -> ModelContainer {
        let schema = Schema([DeviceProfile.self, PersistedContact.self, PersistedMessage.self,
            MessageReaction.self, PersistedChannel.self, ChannelSenderFilter.self, ChannelSenderWatch.self,
            MutedPeer.self, ConversationFlag.self, ScheduledMessage.self, MECPIncident.self,
            PersistedRxLogEntry.self, MapWaypoint.self, LocationTrackPoint.self, HeatmapSample.self, ContactGroup.self])
        return try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
    }

    @MainActor @Test func restoredProfilesSelectOneOptedInRadio() throws {
        let source = try fixtureContainer()
        let destination = try fixtureContainer()
        for (index, seconds) in [10, 20, 20, 30].enumerated() {
            let address = String(format: "00000000-0000-0000-0000-%012d", index)
            source.mainContext.insert(DeviceProfile(
                id: "ble:" + address, displayName: "Radio \(index)", transportRawValue: "ble",
                transportAddress: address, lastConnectedAt: Date(timeIntervalSince1970: Double(seconds)),
                autoConnectOnLaunch: index != 3
            ))
        }
        try source.mainContext.save()
        let document = try AppBackupService.makeDocument(from: source.mainContext)
        var archive = try #require(JSONSerialization.jsonObject(with: document.data) as? [String: Any])
        archive.removeValue(forKey: "settings")
        try AppBackupService.restore(JSONSerialization.data(withJSONObject: archive), into: destination.mainContext)
        let rows = try ModelContext(destination).fetch(FetchDescriptor<DeviceProfile>())
        #expect(rows.count == 4)
        #expect(DeviceHub.launchTarget(in: rows)?.displayName == "Radio 1")
        #expect(DeviceHub.launchTarget(in: rows.reversed())?.displayName == "Radio 1")
        #expect(DeviceHub.launchTarget(in: rows.filter { !$0.autoConnectOnLaunch }) == nil)
    }

    @MainActor @Test func restoreSummaryUsesSingularAndPluralCounts() throws {
        let store = try fixtureContainer()
        let context = store.mainContext
        func summary() throws -> String {
            try AppBackupService.summary(for: AppBackupService.makeDocument(from: context).data)
        }
        #expect(try summary().contains("0 channels, and 0 messages."))
        for index in 1...2 {
            context.insert(PersistedChannel(deviceProfileID: "fixture", index: UInt8(index),
                                            name: "Example", secretHex: String(repeating: "ab", count: 16)))
            context.insert(PersistedMessage(deviceProfileID: "fixture", kind: .channel, channelIndex: 1,
                                            text: "Sample", senderTimestamp: .now, isOutgoing: false))
            try context.save()
            let text = try summary()
            if index == 1 {
                #expect(text.contains("1 channel, and 1 message."))
            } else {
                #expect(text.contains("2 channels, and 2 messages."))
            }
        }
    }

    @MainActor @Test func encryptedArchiveRestoresChannelKey() throws {
        let container = try fixtureContainer()
        let context = container.mainContext
        let sample = String(repeating: "ab", count: 16)
        context.insert(PersistedChannel(deviceProfileID: "fixture", index: 1, name: "Example", secretHex: sample))
        try context.save()
        let document = try AppBackupService.makeDocument(from: context)
        var contents = try #require(JSONSerialization.jsonObject(with: document.data) as? [String: Any])
        contents.removeValue(forKey: "settings") // Never overwrite host preferences.
        let json = try JSONSerialization.data(withJSONObject: contents)
        let summary = try AppBackupService.summary(for: json)
        let encrypted = try BackupEnvelope.seal(json, password: "test passphrase")
        let opened = try BackupEnvelope.open(encrypted, password: "test passphrase")
        #expect(try AppBackupService.summary(for: opened) == summary)
        try context.delete(model: PersistedChannel.self)
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<PersistedChannel>()) == 0)
        try AppBackupService.restore(opened, into: context)
        let channels = try ModelContext(container).fetch(FetchDescriptor<PersistedChannel>())
        #expect(channels.map(\.secretHex) == [sample])
    }
}

extension BackupEnvelopeTests {
    @MainActor @Test func backupPreservesCurrentPathsWithoutRouteHistory() throws {
        let source = try fixtureContainer()
        let paths: [(UInt8, String)] = [(255, ""), (0, ""), (0x42, "a100cc01"), (0x82, "b20000cc0200")]
        for (i, path) in paths.enumerated() {
            let id = String(i)
            let key = String(repeating: "a" + id, count: 32)
            source.mainContext.insert(PersistedContact(id: id, deviceProfileID: "fixture",
                publicKeyHex: key, typeRawValue: 2, flagsRawValue: 0, advertisedName: "Relay " + id,
                lastAdvertisement: .now, lastModified: .now, latitude: 35, longitude: -84,
                outPathLength: path.0, outPathHex: path.1))
        }
        try source.mainContext.save()
        func checkedExport(_ context: ModelContext) throws -> [String: Any] {
            let document = try AppBackupService.makeDocument(from: context)
            let json = try #require(JSONSerialization.jsonObject(with: document.data) as? [String: Any])
            let contacts = try #require(json["contacts"] as? [[String: Any]])
            let settings = try #require(json["settings"] as? [String: Any])
            #expect(contacts.count == paths.count)
            for object in [json, settings] + contacts {
                for field in ["routeHistory", "routes", "routeOriginProfiles", "origin", "lastSuccess", "failures"] {
                    #expect(!object.keys.contains(field))
                }
            }
            return json
        }
        var exported = try checkedExport(source.mainContext)
        // Never restore host preferences. Unknown history fields should not
        // become portable data when importing and exporting again.
        exported.removeValue(forKey: "settings")
        exported["routeHistory"] = [["origin": ["latitude": 12.345678, "longitude": -34.567890]]]
        let data = try JSONSerialization.data(withJSONObject: exported)
        let sealed = try BackupEnvelope.seal(data, password: "synthetic route fixture")
        let opened = try BackupEnvelope.open(sealed, password: "synthetic route fixture")
        let destination = try fixtureContainer()
        try AppBackupService.restore(opened, into: destination.mainContext)
        let restored = ModelContext(destination)
        let rows = try restored.fetch(FetchDescriptor<PersistedContact>()).sorted { $0.id < $1.id }
        #expect(rows.map(\.outPathLength) == paths.map { $0.0 })
        #expect(rows.map(\.outPathHex) == paths.map { $0.1 })
        #expect(rows.allSatisfy { $0.latitude == 35 && $0.longitude == -84 })
        _ = try checkedExport(restored)
    }
}

extension BackupEnvelopeTests {
    @MainActor @Test("Local composer drafts stay out of exported profile records")
    func omitsChatDrafts() throws {
        let store = try fixtureContainer()
        let context = store.mainContext
        context.insert(DeviceProfile(id: "fixture", displayName: "Test", transportRawValue: "ble", transportAddress: "fixture"))
        try context.save()
        func exportedProfiles() throws -> Data {
            let document = try AppBackupService.makeDocument(from: context)
            let json = try #require(JSONSerialization.jsonObject(with: document.data) as? [String: Any])
            let profiles = try #require(json["profiles"] as? [[String: Any]])
            #expect(profiles.count == 1)
            return try JSONSerialization.data(withJSONObject: profiles, options: .sortedKeys)
        }
        let before = try exportedProfiles()
        let address = ChatDraftAddress(profile: "fixture", thread: "channel:3", channelIdentity: "fixture")
        try address.save("Private unsent text", in: store)
        #expect(try address.load(in: store) == "Private unsent text")
        #expect(try exportedProfiles() == before)
    }
}

extension BackupEnvelopeTests {
    @MainActor @Test("Encrypted history keeps the original channel identity across reassignment")
    func archiveChannelIdentity() async throws {
        let source = try fixtureContainer()
        let context = source.mainContext
        let key = Data(repeating: 0xab, count: 16)
        let original = try #require(ChannelDestination.fingerprint(profile: "p", index: 3, secret: key))
        // The channel table at export time is already different from the one at send time.
        context.insert(PersistedChannel(deviceProfileID: "p", index: 3, name: "Replacement",
                                        secretHex: String(repeating: "cd", count: 16)))
        let text = PersistedMessage(deviceProfileID: "p", kind: .channel, channelIndex: 3,
                                    text: "Fixture", senderTimestamp: .now, isOutgoing: true)
        let photo = PersistedMessage(deviceProfileID: "p", kind: .channel, channelIndex: 3,
                                     text: "", senderTimestamp: .now, isOutgoing: true, imageData: Data([1, 2]))
        for row in [text, photo] {
            context.insert(row)
            row.channelFingerprint = original
        }
        let pending = ScheduledMessage(deviceProfileID: "p", threadID: "channel:3", text: "Pending",
                                       scheduledAt: .now.addingTimeInterval(300))
        context.insert(pending)
        pending.channelFingerprint = original
        try context.save()
        let document = try AppBackupService.makeDocument(from: context)
        var object = try #require(JSONSerialization.jsonObject(with: document.data) as? [String: Any])
        object.removeValue(forKey: "settings")
        let data = try JSONSerialization.data(withJSONObject: object)
        let encrypted = try BackupEnvelope.seal(data, password: "synthetic test only")
        let opened = try BackupEnvelope.open(encrypted, password: "synthetic test only")
        let destination = try fixtureContainer()
        try AppBackupService.restore(opened, into: destination.mainContext)
        let restored = ModelContext(destination)
        let messages = try restored.fetch(FetchDescriptor<PersistedMessage>())
        #expect(Set(messages.map(\.id)) == Set([text.id, photo.id]))
        #expect(messages.allSatisfy { $0.channelFingerprint == original })
        let schedules = try restored.fetch(FetchDescriptor<ScheduledMessage>())
        let exported = try #require(object["scheduledMessages"] as? [[String: Any]])
        #expect(exported.count == 1)
        #expect(exported.first?["channelFingerprint"] == nil)
        #expect(schedules.map(\.id) == [pending.id])
        #expect(schedules.first?.restoredForReview == true)
        #expect(try ScheduledMessage.due(in: restored, profile: "p", at: pending.scheduledAt.addingTimeInterval(1)).isEmpty)
        #expect(schedules.allSatisfy { $0.channelFingerprint == nil })
        #expect(try !AppBackupService.summary(for: opened).contains("can’t be resent"))
        let digest = try #require(messages.first?.channelFingerprint)
        let changed = await ChannelDestination.verify(digest, in: restored, profile: "p", index: 3) { _ in
            Issue.record("A reassigned slot should stop before a radio read")
            throw CancellationError()
        }
        #expect(!changed)
        let channel = try #require(restored.fetch(FetchDescriptor<PersistedChannel>()).first)
        channel.secretHex = String(repeating: "ab", count: 16)
        let matched = await ChannelDestination.verify(digest, in: restored, profile: "p", index: 3) { index in
            .init(index: index, name: "Original", secret: key)
        }
        #expect(matched)
    }

    @MainActor @Test("Legacy and malformed channel history remains readable without granting resend eligibility")
    func unverifiedHistory() throws {
        let source = try fixtureContainer()
        let context = source.mainContext
        context.insert(PersistedChannel(deviceProfileID: "p", index: 3, name: "Fixture",
                                        secretHex: String(repeating: "ab", count: 16)))
        for label in ["legacy", "invalid", "short", "incoming", "direct"] {
            let row = PersistedMessage(deviceProfileID: "p", kind: label == "direct" ? .direct : .channel,
                channelIndex: 3, text: label, senderTimestamp: .now, isOutgoing: label != "incoming")
            context.insert(row)
            if label == "direct" || label == "incoming" { row.channelFingerprint = Data(repeating: 1, count: 32) }
        }
        try context.save()
        let document = try AppBackupService.makeDocument(from: context)
        var object = try #require(JSONSerialization.jsonObject(with: document.data) as? [String: Any])
        object.removeValue(forKey: "settings")
        var rows = try #require(object["messages"] as? [[String: Any]])
        #expect(rows.allSatisfy { $0["channelFingerprint"] == nil })
        for i in rows.indices {
            switch rows[i]["text"] as? String {
            case "invalid": rows[i]["channelFingerprint"] = String(repeating: "!", count: 44)
            case "short": rows[i]["channelFingerprint"] = Data(repeating: 1, count: 31).base64EncodedString()
            case "incoming", "direct": rows[i]["channelFingerprint"] = Data(repeating: 1, count: 32).base64EncodedString()
            default: break
            }
        }
        object["messages"] = rows
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(try AppBackupService.summary(for: data).contains("3 outgoing channel messages lack their original key fingerprints"))
        let destination = try fixtureContainer()
        try AppBackupService.restore(data, into: destination.mainContext)
        let restored = ModelContext(destination)
        let saved = try restored.fetch(FetchDescriptor<PersistedMessage>())
        #expect(saved.count == 5)
        #expect(saved.allSatisfy { $0.channelFingerprint == nil })
    }
}

extension BackupEnvelopeTests {
    @MainActor @Test("Restore preserves hidden rows and mention-only unread counts, including a disk reopen")
    func restoredMessageVisibility() throws {
        let source = try fixtureContainer()
        let context = source.mainContext
        let channel = PersistedChannel(deviceProfileID: "p", index: 3, name: "Fixture", secretHex: "")
        context.insert(channel)
        channel.notificationLevelRawValue = ConversationNotificationLevel.mentions.rawValue
        for label in ["mention", "ordinary", "hidden"] {
            let message = PersistedMessage(deviceProfileID: "p", kind: .channel, channelIndex: 3,
                text: label, senderTimestamp: .now, isOutgoing: false,
                isRead: label == "hidden", isMention: label == "mention")
            context.insert(message)
            message.isKeywordFiltered = label == "hidden"
        }
        try context.save()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("restore.store")
        let schema = source.schema
        func openStore() throws -> ModelContainer {
            try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
        }
        let exported = try AppBackupService.makeDocument(from: context)
        var json = try #require(JSONSerialization.jsonObject(with: exported.data) as? [String: Any])
        json.removeValue(forKey: "settings")
        let archive = try BackupEnvelope.seal(JSONSerialization.data(withJSONObject: json), password: "synthetic roundtrip")
        do {
            let destination = try openStore()
            destination.mainContext.insert(PersistedChannel(deviceProfileID: "p", index: 3, name: "Old", secretHex: ""))
            try destination.mainContext.save()
            try AppBackupService.restore(BackupEnvelope.open(archive, password: "synthetic roundtrip"),
                                         into: destination.mainContext)
        }
        do {
            let restored = try openStore()
            let rows = try restored.mainContext.fetch(FetchDescriptor<PersistedMessage>())
            #expect(rows.count == 3)
            #expect(rows.filter(\.isKeywordFiltered).map(\.text) == ["hidden"])
            #expect(rows.filter(\.isMention).map(\.text) == ["mention"])
            #expect(UnreadCounter.alertingUnreadCount(profileID: "p", modelContext: restored.mainContext) == 1)
        }
        var legacy = try #require(json["messages"] as? [[String: Any]])
        for i in legacy.indices {
            legacy[i].removeValue(forKey: "isKeywordFiltered")
            legacy[i].removeValue(forKey: "isMention")
        }
        json["messages"] = legacy
        let old = try fixtureContainer()
        try AppBackupService.restore(JSONSerialization.data(withJSONObject: json), into: old.mainContext)
        let rows = try old.mainContext.fetch(FetchDescriptor<PersistedMessage>())
        #expect(rows.count == 3)
        #expect(rows.allSatisfy { !$0.isMention && !$0.isKeywordFiltered })
    }
}

extension BackupEnvelopeTests {
    @MainActor @Test("Compact export preserves multiple pages, hidden images and unsaved changes")
    func compactPages() throws {
        let source = try fixtureContainer()
        let context = source.mainContext
        let photo = Data(repeating: 0xff, count: 32768)
        var ids = Set<UUID>()
        for i in 0..<513 {
            let row = PersistedMessage(deviceProfileID: "lab", kind: .channel, channelIndex: 1,
                text: "Row / \(i) 🛰", senderTimestamp: .now, isOutgoing: false,
                isDeletedLocally: i == 256, imageData: i == 256 ? photo : nil)
            context.insert(row)
            ids.insert(row.id)
        }
        try context.save()
        let data = try AppBackupService.makeDocument(from: context).data
        #expect(!data.contains(10))
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "settings")
        let legacy = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        #expect(data.count < legacy.count)
        let compact = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        for input in [compact, legacy] {
            let encrypted = try BackupEnvelope.seal(input, password: "test-only")
            let destination = try fixtureContainer()
            try AppBackupService.restore(BackupEnvelope.open(encrypted, password: "test-only"), into: destination.mainContext)
            let rows = try destination.mainContext.fetch(FetchDescriptor<PersistedMessage>())
            #expect(rows.count == 513)
            #expect(Set(rows.map(\.id)) == ids)
            #expect(rows.filter(\.isDeletedLocally).compactMap(\.imageData) == [photo])
        }
        let pending = PersistedMessage(deviceProfileID: "lab", kind: .channel, channelIndex: 1,
            text: "Pending edit", senderTimestamp: .now, isOutgoing: false)
        context.insert(pending)
        let dirty = try AppBackupService.makeDocument(from: context).data
        let root = try #require(JSONSerialization.jsonObject(with: dirty) as? [String: Any])
        let records = try #require(root["messages"] as? [[String: Any]])
        #expect(records.count == 514)
        #expect(records.contains { $0["text"] as? String == "Pending edit" })
        #expect(context.hasChanges)
    }

    @MainActor @Test("Pruning expired RX rows respects profile, cutoff and unsaved messages")
    func scopedPruning() throws {
        let store = try fixtureContainer()
        let context = store.mainContext
        context.autosaveEnabled = false
        let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
        func insert(_ profile: String, _ offset: TimeInterval) -> UUID {
            let row = PersistedRxLogEntry(deviceProfileID: profile, receivedAt: cutoff.addingTimeInterval(offset),
                payloadTypeRawValue: 5, pathLengthRawValue: 1, pathNodesHex: "aa", snr: nil,
                rssi: nil, senderPublicKeyPrefixHex: nil, packetHash: "sample")
            context.insert(row)
            return row.id
        }
        for _ in 0..<600 { _ = insert("a", -1) }
        let retained = [insert("a", 0), insert("a", 1), insert("b", -1)]
        try context.save()
        context.insert(PersistedMessage(deviceProfileID: "a", kind: .channel, channelIndex: 1,
            text: "unsaved", senderTimestamp: .now, isOutgoing: false))
        let pending = insert("a", 2)
        for _ in 0..<2 {
            try PersistedRxLogEntry.prune(in: context, profileID: "a", before: cutoff)
            let check = ModelContext(store)
            let rows = try check.fetch(FetchDescriptor<PersistedRxLogEntry>())
            #expect(Set(rows.map(\.id)) == Set(retained))
            #expect(try check.fetchCount(FetchDescriptor<PersistedMessage>()) == 0)
            #expect(context.hasChanges)
        }
        try context.save()
        let fresh = ModelContext(store)
        let rows = try fresh.fetch(FetchDescriptor<PersistedRxLogEntry>())
        #expect(Set(rows.map(\.id)) == Set(retained + [pending]))
        #expect(try fresh.fetchCount(FetchDescriptor<PersistedMessage>()) == 1)
    }
}
