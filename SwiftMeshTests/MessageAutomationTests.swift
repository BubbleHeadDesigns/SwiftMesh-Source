//
//  MessageAutomationTests.swift
//  SwiftMeshTests
//
//  Which incoming messages set off a Message Automations rule, and the
//  Shortcuts URL it opens.
//

import Foundation
import SwiftData
import MeshCore
import Testing
@testable import SwiftMesh

@Suite("Message automations")
struct MessageAutomationTests {
    private let weather = MessageAutomationRule.Conversation(profileID: "P1", threadID: "channel:3", name: "#weather")

    @Test("An empty rule that alerts matches any message")
    func emptyRuleMatchesAnything() {
        let rule = MessageAutomationRule(name: "All")
        #expect(rule.matches(senderName: nil, profileID: "P1", threadID: "channel:0", text: "hello"))
    }

    @Test("From matches the sender's name, ignoring case, accents, # and @")
    func fromMatching() {
        var rule = MessageAutomationRule(name: "Summit")
        rule.fromName = "  @Summit  Base "
        #expect(rule.matches(senderName: "summit base", profileID: "P1", threadID: "direct:ab", text: "hi"))
        #expect(rule.matches(senderName: "SÚMMIT BASE", profileID: "P1", threadID: "direct:ab", text: "hi"))
        #expect(!rule.matches(senderName: "Summit", profileID: "P1", threadID: "direct:ab", text: "hi"))
        #expect(!rule.matches(senderName: nil, profileID: "P1", threadID: "channel:0", text: "hi"))
    }

    @Test("Name Contains matches part of the sender's name")
    func fromContains() {
        var rule = MessageAutomationRule(name: "STS")
        rule.fromName = "sts"
        rule.fromMatch = .contains
        #expect(rule.matches(senderName: "MeshCore-⚓STS T096", profileID: "P1", threadID: "direct:ab", text: "hi"))
        #expect(!rule.matches(senderName: "Summit", profileID: "P1", threadID: "direct:ab", text: "hi"))
        rule.fromMatch = .is
        #expect(!rule.matches(senderName: "MeshCore-⚓STS T096", profileID: "P1", threadID: "direct:ab", text: "hi"))
    }

    @Test("Rules saved before Name Contains existed still load, as Name Is")
    func decodesOlderRules() throws {
        let old = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Old","isEnabled":true,"fromName":"Summit","keyword":"","alert":true,"shortcutName":""}]"#
        let rules = try JSONDecoder().decode([MessageAutomationRule].self, from: Data(old.utf8))
        #expect(rules.first?.fromMatch == .is)
    }

    @Test("A conversation limits the rule to that thread on that radio")
    func conversationScope() {
        var rule = MessageAutomationRule(name: "Weather")
        rule.conversation = weather
        #expect(rule.matches(senderName: "X", profileID: "P1", threadID: "channel:3", text: "rain"))
        #expect(!rule.matches(senderName: "X", profileID: "P1", threadID: "channel:4", text: "rain"))
        #expect(!rule.matches(senderName: "X", profileID: "P2", threadID: "channel:3", text: "rain"))
    }

    @Test("Containing is a case-insensitive substring")
    func keyword() {
        var rule = MessageAutomationRule(name: "Net")
        rule.keyword = "net check"
        #expect(rule.matches(senderName: nil, profileID: "P1", threadID: "channel:0", text: "Starting NET CHECK now"))
        #expect(!rule.matches(senderName: nil, profileID: "P1", threadID: "channel:0", text: "network"))
    }

    @Test("Disabled rules, and rules with nothing to do, never match")
    func inertRules() {
        var disabled = MessageAutomationRule(name: "Off")
        disabled.isEnabled = false
        #expect(!disabled.matches(senderName: nil, profileID: "P1", threadID: "channel:0", text: "x"))

        var nothing = MessageAutomationRule(name: "Nothing")
        nothing.alert = false
        nothing.shortcutName = "   "
        #expect(!nothing.matches(senderName: nil, profileID: "P1", threadID: "channel:0", text: "x"))

        nothing.shortcutName = "Log It"
        #expect(nothing.matches(senderName: nil, profileID: "P1", threadID: "channel:0", text: "x"))
    }

    @Test("The shortcut URL passes the name and the message as text input, encoded")
    func shortcutURL() throws {
        let url = try #require(MessageAutomationRule.shortcutURL(name: "Log It & Ping", input: "Summit: rain 5mm?"))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "shortcuts")
        #expect(components.host == "run-shortcut")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["name"] == "Log It & Ping")
        #expect(items["input"] == "text")
        #expect(items["text"] == "Summit: rain 5mm?")
    }

    @Test("Rules survive a save and reload")
    func storeRoundTrip() {
        let saved = MessageAutomationStore.rules()
        defer { MessageAutomationStore.setRules(saved) }
        var rule = MessageAutomationRule(name: "Round trip")
        rule.conversation = weather
        rule.shortcutName = "Log It"
        MessageAutomationStore.setRules([rule])
        #expect(MessageAutomationStore.rules() == [rule])
    }
}

@MainActor
@Suite("Scheduled message persistence")
struct ScheduledMessageQueueTests {
    private func container() throws -> ModelContainer {
        let store = try ModelContainer(for: ScheduledMessage.self, PersistedChannel.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        store.mainContext.insert(PersistedChannel(deviceProfileID: "p", index: 3, name: "Fixture",
                                                   secretHex: String(repeating: "ab", count: 16)))
        try store.mainContext.save()
        return store
    }

    @Test("A failed schedule preserves the draft and cannot leak into the next save")
    func failedSchedule() throws {
        let store = try container()
        let sender = store.mainContext
        let unrelated = ScheduledMessage(deviceProfileID: "other", threadID: "room:a", text: "Keep", scheduledAt: .now)
        sender.insert(unrelated)
        var draft = "Check in"
        let date = Date.now.addingTimeInterval(900)
        let failing = ScheduledMessageQueue(container: store) { _ in throw CocoaError(.fileWriteOutOfSpace) }
        do {
            try failing.enqueue(draft: &draft, profile: "p", threadID: "channel:3", at: date)
            Issue.record("Expected a failed save")
        } catch let error as CocoaError { #expect(error.code == .fileWriteOutOfSpace) }
        #expect(draft == "Check in")
        #expect(sender.hasChanges)
        try sender.save()
        let request = FetchDescriptor<ScheduledMessage>()
        #expect(try sender.fetch(request).map(\.id) == [unrelated.id])
        try ScheduledMessageQueue(container: store).enqueue(draft: &draft, profile: "p", threadID: "channel:3", at: date)
        #expect(draft.isEmpty)
        let saved = try sender.fetch(request).filter { $0.deviceProfileID == "p" }
        #expect(saved.count == 1)
        #expect(saved.first?.text == "Check in")
        #expect(saved.first?.threadID == "channel:3")
        #expect(saved.first?.scheduledAt == date)
    }

    @Test("A cancellation failure leaves the right radio and conversation queued until retry")
    func failedCancellation() throws {
        let store = try container()
        let queue = ScheduledMessageQueue(container: store)
        var draft = "Later"
        let sender = store.mainContext
        try queue.enqueue(draft: &draft, profile: "p", threadID: "direct:a", at: .now.addingTimeInterval(600))
        let request = FetchDescriptor<ScheduledMessage>()
        let id = try #require(sender.fetch(request).first?.id)
        let failing = ScheduledMessageQueue(container: store) { _ in throw CocoaError(.fileWriteOutOfSpace) }
        do {
            try failing.cancel(id: id, profile: "p", threadID: "direct:a")
            Issue.record("Expected cancellation to fail")
        } catch let error as CocoaError { #expect(error.code == .fileWriteOutOfSpace) }
        for (profile, thread) in [("q", "direct:a"), ("p", "channel:3")] {
            do {
                try queue.cancel(id: id, profile: profile, threadID: thread)
                Issue.record("Unexpected cross-conversation cancellation")
            } catch ScheduledMessageQueue.QueueError.noLongerPending {}
        }
        #expect(try sender.fetch(request).map(\.id) == [id])
        let dueTime = Date.now.addingTimeInterval(601)
        #expect(queue.stillPending(id: id, profile: "p", threadID: "direct:a", fingerprint: nil, at: dueTime))
        try queue.cancel(id: id, profile: "p", threadID: "direct:a")
        #expect(!queue.stillPending(id: id, profile: "p", threadID: "direct:a", fingerprint: nil, at: dueTime))
        #expect(try sender.fetch(request).isEmpty)
        do {
            try queue.cancel(id: id, profile: "p", threadID: "direct:a")
            Issue.record("A stale cancellation should fail")
        } catch ScheduledMessageQueue.QueueError.noLongerPending {}
    }

    @Test("A custom time that passed while the sheet was open keeps the draft")
    func elapsedTime() throws {
        let store = try container()
        var draft = "Keep"
        do {
            try ScheduledMessageQueue(container: store).enqueue(
                draft: &draft, profile: "p", threadID: "room:a", at: .now.addingTimeInterval(-1))
            Issue.record("Expected an elapsed time error")
        } catch ScheduledMessageQueue.QueueError.timePassed {}
        #expect(draft == "Keep")
        #expect(try store.mainContext.fetchCount(FetchDescriptor<ScheduledMessage>()) == 0)
    }
}

extension ScheduledMessageQueueTests {
    @Test("The scheduler includes the due instant and excludes the one-hour cutoff per radio")
    func deliveryWindow() throws {
        let store = try container()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func insert(_ offset: TimeInterval, _ thread: String, profile: String = "p") -> ScheduledMessage {
            let message = ScheduledMessage(deviceProfileID: profile, threadID: thread,
                text: "Test", scheduledAt: now.addingTimeInterval(offset), createdAt: now.addingTimeInterval(-86400))
            store.mainContext.insert(message)
            return message
        }
        let due = insert(0, "channel:3")
        let upcoming = insert(1, "channel:3")
        let expired = insert(-3600, "direct:ab")
        let lastSecond = insert(-3599, "room:cd")
        let old = insert(-86400, "channel:3")
        _ = insert(-30, "channel:3", profile: "other")
        try store.mainContext.save()
        let context = ModelContext(store)
        let candidates = try ScheduledMessage.due(in: context, profile: "p", at: now)
        #expect(candidates.map(\.id) == [lastSecond.id, due.id])
        #expect(due.deliveryState(at: now) == .due)
        #expect(upcoming.deliveryState(at: now) == .upcoming)
        #expect(expired.deliveryState(at: now) == .expired)
        #expect(old.deliveryState(at: now) == .expired)
        // Recheck an already-fetched candidate when a batch takes time.
        #expect(candidates.first?.deliveryState(at: now.addingTimeInterval(1)) == .expired)
        #expect(try ScheduledMessage.due(in: context, profile: "p", at: now.addingTimeInterval(1)).map(\.id)
                == [due.id, upcoming.id])
    }

    @Test("Expired schedules survive reconnect checks and can be removed without sending")
    func expiredRetention() throws {
        let store = try container()
        let queue = ScheduledMessageQueue(container: store)
        var draft = "Retain this text"
        let date = Date.now.addingTimeInterval(900)
        try queue.enqueue(draft: &draft, profile: "p", threadID: "channel:3", at: date)
        for delay in [3600.0, 3630, 86400] {
            #expect(try ScheduledMessage.due(in: store.mainContext, profile: "p",
                at: date.addingTimeInterval(delay)).isEmpty)
        }
        let context = ModelContext(store)
        let row = try #require(context.fetch(FetchDescriptor<ScheduledMessage>()).first)
        #expect(row.text == "Retain this text")
        try queue.cancel(id: row.id, profile: "p", threadID: "channel:3")
        #expect(try store.mainContext.fetchCount(FetchDescriptor<ScheduledMessage>()) == 0)
    }
}

@MainActor
@Suite("Local chat drafts")
struct ChatDraftTests {
    private func insertProfile(_ id: String, in store: ModelContainer) throws {
        let context = ModelContext(store)
        context.insert(DeviceProfile(id: id, displayName: "Fixture", transportRawValue: "ble", transportAddress: id))
        try context.save()
    }

    @Test("A stale preview, autosave or clear cannot replace a newer draft")
    func concurrentEdits() throws {
        let store = try ModelContainer(for: DeviceProfile.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try insertProfile("p", in: store)
        let address = ChatDraftAddress(profile: "p", thread: "direct:ab")
        let original = "Please send coordinates"
        try address.save(original, in: store)
        let request = try #require(DraftShortener(draft: original, address: address, limit: 160))
        let proposal = try #require(request.local)
        try address.save("other window", in: store, replacing: original)
        for attempted in [proposal.text, "local edit", ""] {
            do {
                try address.save(attempted, in: store, replacing: original) { _ in Issue.record("Unexpected commit") }
                Issue.record("Expected a conflict")
            } catch ChatDraftAddress.DraftError.changed(let current) {
                #expect(current == "other window")
            }
        }
        try address.save("third edit", in: store, replacing: "other window")
        #expect(throws: ChatDraftAddress.DraftError.self) {
            try address.save("local edit", in: store, replacing: "other window")
        }
        #expect(try address.load(in: store) == "third edit")
        try address.save("local edit", in: store, replacing: "third edit")
        #expect(try address.load(in: store) == "local edit")
    }

    @Test("Draft conflicts compare wire bytes and tolerate identical writes")
    func exactDraftBytes() throws {
        let store = try ModelContainer(for: DeviceProfile.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try insertProfile("p", in: store)
        let address = ChatDraftAddress(profile: "p", thread: "room:ab")
        let first = "café"
        let second = first.decomposedStringWithCanonicalMapping
        try address.save(first, in: store, replacing: "")
        try address.save(second, in: store, replacing: first)
        #expect(try address.load(in: store).utf8.elementsEqual(second.utf8))
        try address.save(second, in: store, replacing: first) { _ in Issue.record("Redundant save") }
        #expect(throws: ChatDraftAddress.DraftError.self) {
            try address.save("", in: store, replacing: first)
        }
        try address.save("", in: store, replacing: second)
        #expect(throws: ChatDraftAddress.DraftError.self) {
            try address.save("late", in: store, replacing: second)
        }
        #expect(try address.load(in: store).isEmpty)
    }

    @Test("Failed replacement retries against the original and preserves other chats")
    func replacementFailure() throws {
        let store = try ModelContainer(for: DeviceProfile.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try insertProfile("p", in: store)
        let address = ChatDraftAddress(profile: "p", thread: "direct:ab")
        let room = ChatDraftAddress(profile: "p", thread: "room:ab")
        try address.save("Please wait", in: store)
        try room.save("separate", in: store)
        #expect(throws: CocoaError.self) {
            try address.save("wait", in: store, replacing: "Please wait") { _ in throw CocoaError(.fileWriteOutOfSpace) }
        }
        #expect(try address.load(in: store) == "Please wait")
        try address.save("wait", in: store, replacing: "Please wait")
        #expect(try address.load(in: store) == "wait")
        #expect(try room.load(in: store) == "separate")
    }

    @Test("Drafts survive reopening the store, preserve exact text and stay scoped to the radio and destination")
    func reopen() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("fixture.store")
        let channel = ChatDraftAddress(profile: "p", thread: "channel:3", channelIdentity: "first")
        let direct = ChatDraftAddress(profile: "p", thread: "direct:ab")
        let room = ChatDraftAddress(profile: "p", thread: "room:ab")
        let other = ChatDraftAddress(profile: "q", thread: "channel:3", channelIdentity: "first")
        let text = "  café 📡\nsecond line  "
        do {
            let store = try ModelContainer(for: DeviceProfile.self, configurations: ModelConfiguration(url: url))
            try insertProfile("p", in: store)
            try insertProfile("q", in: store)
            let profile = try #require(store.mainContext.fetch(FetchDescriptor<DeviceProfile>()).first { $0.id == "p" })
            try channel.save(text, in: store)
            try direct.save("private", in: store)
            try room.save("room", in: store)
            try other.save("other", in: store)
            profile.isFavorite = true
            try store.mainContext.save()
        }
        let store = try ModelContainer(for: DeviceProfile.self, configurations: ModelConfiguration(url: url))
        #expect(try channel.load(in: store) == text)
        #expect(try ChatDraftAddress(profile: "p", thread: "channel:3", channelIdentity: "replacement").load(in: store).isEmpty)
        #expect(try direct.load(in: store) == "private")
        try direct.save("", in: store)
        #expect(try direct.load(in: store).isEmpty)
        #expect(try room.load(in: store) == "room")
        #expect(try other.load(in: store) == "other")
        #expect(try channel.load(in: store) == text)
    }

    @Test("Failed writes preserve the prior draft and removing a profile discards its drafts")
    func failedSaveAndRemoval() throws {
        let store = try ModelContainer(for: DeviceProfile.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try insertProfile("p", in: store)
        let address = ChatDraftAddress(profile: "p", thread: "direct:ab")
        try address.save("old", in: store)
        do {
            try address.save("new", in: store) { _ in throw CocoaError(.fileWriteOutOfSpace) }
            Issue.record("Expected a failed write")
        } catch let error as CocoaError { #expect(error.code == .fileWriteOutOfSpace) }
        #expect(try address.load(in: store) == "old")
        try address.save("new", in: store)
        #expect(try address.load(in: store) == "new")
        let context = store.mainContext
        context.delete(try #require(context.fetch(FetchDescriptor<DeviceProfile>()).first))
        try context.save()
        do {
            try address.save("late", in: store)
            Issue.record("A late flush must not recreate a removed radio")
        } catch ChatDraftAddress.DraftError.missingProfile {}
        try insertProfile("p", in: store)
        #expect(try address.load(in: store).isEmpty)
    }
}

@MainActor
@Suite("Manual resend")
struct ManualResendTests {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: PersistedMessage.self, MessageReaction.self, PersistedContact.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func row(_ context: ModelContext, status: DeliveryStatus = .failed,
                     kind: MessageKind = .channel, text: String = "Again") -> PersistedMessage {
        let message = PersistedMessage(deviceProfileID: "p", kind: kind, channelIndex: 3,
            text: text, senderTimestamp: .now, isOutgoing: true, deliveryStatus: status)
        context.insert(message)
        return message
    }

    @Test("Offline and rejected resends preserve the original status and report no queue handoff")
    func rejected() async throws {
        let store = try container()
        let context = store.mainContext
        let center = MessagingCenter(modelContext: context)
        for status in [DeliveryStatus.sent, .acknowledged, .failed, .notApplicable] {
            let original = row(context, status: status)
            try context.save()
            let offline = await center.retry(original) { _ in nil }
            #expect(offline == .offline && !offline.wasQueued)
            let result = MessagingCenter.attemptRetry(original, in: context, profile: "p", senderName: "Node",
                contactsLookup: { _ in nil }, enqueue: { _ in nil })
            #expect(result == .rejected && !result.wasQueued)
            #expect(original.deliveryStatus == status && !original.isDeleted)
            #expect(!context.hasChanges)
        }
        #expect(try ModelContext(store).fetchCount(FetchDescriptor<PersistedMessage>()) == 4)
    }

    @Test("In-flight, hidden, incoming, wrong-radio and invalid messages never reach the sender")
    func invalid() throws {
        let store = try container()
        let context = store.mainContext
        func attempt(_ message: PersistedMessage) -> MessagingCenter.RetryOutcome {
            MessagingCenter.attemptRetry(message, in: context, profile: "p", senderName: "Node",
                contactsLookup: { _ in nil }, enqueue: { _ in
                    Issue.record("Unexpected handoff")
                    return nil
                })
        }
        #expect(attempt(row(context, status: .sending)) == .inProgress)
        let original = row(context)
        original.isDeletedLocally = true
        #expect(attempt(original) == .unavailable)
        original.isDeletedLocally = false
        original.isOutgoing = false
        #expect(attempt(original) == .unavailable)
        original.isOutgoing = true
        original.deviceProfileID = "other"
        #expect(attempt(original) == .unavailable)
        #expect(attempt(row(context, text: "   ")) == .invalidContent)
        #expect(attempt(row(context, text: String(repeating: "x", count: MeshMessageLimits.maxTextBytes))) == .invalidContent)
        let corrupt = row(context)
        corrupt.imageData = Data([0, 1, 2])
        #expect(attempt(corrupt) == .invalidContent)
        #expect(attempt(row(context, kind: .direct)) == .unavailable)
        let missing = row(context, kind: .room)
        missing.peerPublicKeyHex = String(repeating: "aa", count: 32)
        #expect(attempt(missing) == .unavailable)
    }

    @Test("Retry replaces a failed row only after queueing and preserves a previously successful send")
    func accepted() throws {
        let store = try container()
        let context = store.mainContext
        let failed = row(context)
        let success = row(context, status: .acknowledged)
        let failedID = failed.id
        let successID = success.id
        try context.save()
        for original in [failed, success] {
            let result = MessagingCenter.attemptRetry(original, in: context, profile: "p", senderName: "Node",
                contactsLookup: { _ in nil }, enqueue: { target in
                    guard case .channel(3) = target else { return nil }
                    return row(context, status: .sending)
                })
            #expect(result == .queued && result.wasQueued)
        }
        let reopened = ModelContext(store)
        let saved = try reopened.fetch(FetchDescriptor<PersistedMessage>())
        #expect(saved.count == 3)
        #expect(!saved.contains { $0.id == failedID })
        #expect(saved.first { $0.id == successID }?.deliveryStatus == .acknowledged)
        #expect(saved.filter { $0.deliveryStatus == .sending }.count == 2)
        #expect(MessagingCenter.RetryOutcome.queuedHistoryWarning.wasQueued)
    }
}

extension ManualResendTests {
    @Test("Direct and room resends require a matching contact on the original radio")
    func peerRouting() throws {
        let store = try container()
        let context = store.mainContext
        let hex = String(repeating: "ab", count: 32)
        let contact = PersistedContact(id: "fixture", deviceProfileID: "p", publicKeyHex: hex,
            typeRawValue: 1, flagsRawValue: 0, advertisedName: "Test", lastAdvertisement: .now,
            lastModified: .now, latitude: 0, longitude: 0, outPathLength: 0, outPathHex: "")
        context.insert(contact)
        for kind in [MessageKind.direct, .room] {
            let original = row(context, kind: kind)
            original.peerPublicKeyHex = hex
            original.channelIndex = nil
            contact.deviceProfileID = "other"
            let mismatch = MessagingCenter.attemptRetry(original, in: context, profile: "p", senderName: "",
                contactsLookup: { _ in contact }, enqueue: { _ in
                    Issue.record("Unexpected handoff to a different radio")
                    return nil
                })
            #expect(mismatch == .unavailable)
            contact.deviceProfileID = "p"
            let result = MessagingCenter.attemptRetry(original, in: context, profile: "p", senderName: "",
                contactsLookup: { $0 == hex ? contact : nil }, enqueue: { target in
                    switch (target, kind) {
                    case (.direct(let peer), .direct), (.room(let peer), .room):
                        #expect(peer === contact)
                    default: Issue.record("Wrong destination type")
                    }
                    return nil
                })
            #expect(result == .rejected && original.deliveryStatus == .failed)
        }
    }

    @Test("A storage failure after handoff warns without prompting a duplicate resend")
    func storageFailure() throws {
        let store = try container()
        let context = store.mainContext
        context.autosaveEnabled = false
        let original = row(context)
        try context.save()
        var attempts = 0
        let result = MessagingCenter.attemptRetry(original, in: context, profile: "p", senderName: "Node",
            contactsLookup: { _ in nil }, save: { _ in throw CocoaError(.fileWriteOutOfSpace) },
            enqueue: { _ in
                attempts += 1
                return row(context, status: .sending)
            })
        #expect(attempts == 1)
        #expect(result == .queuedHistoryWarning && result.wasQueued)
        #expect(!original.isDeleted && original.deliveryStatus == .failed)
        let reopened = ModelContext(store)
        #expect(try reopened.fetch(FetchDescriptor<PersistedMessage>()).map(\.id) == [original.id])
    }
}

extension ScheduledMessageQueueTests {
    @Test("Channel verification rejects legacy records, reassigned slots, stale mirrors and failed radio reads")
    func verifyDestination() async throws {
        let store = try container()
        let context = store.mainContext
        let original = Data(repeating: 0xab, count: 16)
        let replacement = Data(repeating: 0xcd, count: 16)
        let expected = try #require(ChannelDestination.current(in: context, profile: "p", index: 3))
        let channel = try #require(context.fetch(FetchDescriptor<PersistedChannel>()).first)
        func verify(_ digest: Data?, _ key: Data, index: UInt8 = 3) async -> Bool {
            await ChannelDestination.verify(digest, in: context, profile: "p", index: 3) { _ in
                ChannelInfo(index: index, name: "Renamed", secret: key)
            }
        }
        #expect(await verify(expected, original))
        #expect(!(await verify(nil, original)))
        #expect(!(await verify(expected, replacement)))
        #expect(!(await verify(expected, original, index: 4)))
        #expect(ChannelDestination.fingerprint(profile: "q", index: 3, secret: original) != expected)
        #expect(ChannelDestination.fingerprint(profile: "p", index: 4, secret: original) != expected)
        #expect(ChannelDestination.fingerprint(profile: "p", index: 3, secret: Data(repeating: 0, count: 16)) == nil)
        #expect(ChannelDestination.fingerprint(profile: "p", index: 3, secret: Data([1])) == nil)
        let failed = await ChannelDestination.verify(expected, in: context, profile: "p", index: 3) { _ in
            throw CancellationError()
        }
        #expect(!failed)
        let changed = await ChannelDestination.verify(expected, in: context, profile: "p", index: 3) { _ in
            channel.secretHex = String(repeating: "cd", count: 16)
            return ChannelInfo(index: 3, name: "Fixture", secret: original)
        }
        #expect(!changed)
        #expect(!(await verify(expected, replacement)))
        #expect(!(await verify(expected, original)))
    }

    @Test("Schedules pin their destination and cancellation or expiration during readback stops handoff")
    func pinnedSchedule() throws {
        let store = try container()
        let queue = ScheduledMessageQueue(container: store)
        let date = Date.now.addingTimeInterval(600)
        var draft = "Synthetic"
        do {
            try queue.enqueue(draft: &draft, profile: "p", threadID: "channel:9", at: date)
            Issue.record("Missing channel accepted")
        } catch ScheduledMessageQueue.QueueError.unknownChannel {}
        #expect(draft == "Synthetic")
        try queue.enqueue(draft: &draft, profile: "p", threadID: "channel:3", at: date)
        let context = ModelContext(store)
        let entry = try #require(context.fetch(FetchDescriptor<ScheduledMessage>()).first)
        let id = entry.id
        let digest = try #require(entry.channelFingerprint)
        #expect(digest == ChannelDestination.current(in: context, profile: "p", index: 3))
        func pending(at now: Date) -> Bool {
            queue.stillPending(id: id, profile: "p", threadID: "channel:3", fingerprint: digest, at: now)
        }
        #expect(pending(at: date))
        #expect(!pending(at: date.addingTimeInterval(3600)))
        try queue.cancel(id: id, profile: "p", threadID: "channel:3")
        #expect(!pending(at: date))
    }
}

@MainActor
@Suite("Message delivery reliability")
struct MessageDeliveryTests {
    private func store() throws -> ModelContainer {
        try ModelContainer(for: PersistedMessage.self, MessageReaction.self, ScheduledMessage.self,
                           PersistedChannel.self, PersistedRxLogEntry.self, PersistedContact.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @Test("Scheduled handoff is atomic on failure, rejects changed content and cannot run twice")
    func handoff() throws {
        let db = try store()
        let peer = String(repeating: "ab", count: 32)
        let now = Date.now
        let entry = ScheduledMessage(deviceProfileID: "p", threadID: "direct:" + peer, text: "Hello", scheduledAt: now)
        db.mainContext.insert(entry)
        try db.mainContext.save()
        let id = entry.id
        func draft(_ text: String = "Hello") -> PersistedMessage {
            PersistedMessage(deviceProfileID: "p", kind: .direct, peerPublicKeyHex: peer,
                             text: text, senderTimestamp: now, isOutgoing: true, deliveryStatus: .sending)
        }
        let queue = ScheduledMessageQueue(container: db)
        let failed = ScheduledMessageQueue(container: db) { _ in throw CocoaError(.fileWriteOutOfSpace) }
        #expect(throws: CocoaError.self) { try failed.handoff(id: id, outgoing: draft(), at: now) }
        #expect(throws: ScheduledMessageQueue.QueueError.self) { try queue.handoff(id: id, outgoing: draft("Changed"), at: now) }
        #expect(throws: ScheduledMessageQueue.QueueError.self) {
            try queue.handoff(id: id, outgoing: draft(), at: now.addingTimeInterval(3600))
        }
        #expect(try ModelContext(db).fetchCount(FetchDescriptor<ScheduledMessage>()) == 1)
        #expect(try ModelContext(db).fetchCount(FetchDescriptor<PersistedMessage>()) == 0)
        let saved = try queue.handoff(id: id, outgoing: draft(), at: now)
        let row = try #require(db.mainContext.model(for: saved) as? PersistedMessage)
        #expect(row.text == "Hello" && row.deliveryStatus == .sending)
        #expect(throws: ScheduledMessageQueue.QueueError.self) { try queue.handoff(id: id, outgoing: draft(), at: now) }
        #expect(try ModelContext(db).fetchCount(FetchDescriptor<ScheduledMessage>()) == 0)
        #expect(try ModelContext(db).fetchCount(FetchDescriptor<PersistedMessage>()) == 1)
    }

    @Test("Replay matching spans prefix resolution without merging peers, channels, profiles or clocks")
    func replay() throws {
        let db = try store()
        let context = db.mainContext
        let prefix = "123456789abc"
        let timestamp = Date(timeIntervalSince1970: 100)
        func incoming(_ peer: String?, channel: UInt8? = nil, profile: String = "p", date: Date? = nil) -> PersistedMessage {
            PersistedMessage(deviceProfileID: profile, kind: channel == nil ? .direct : .channel,
                             peerPublicKeyHex: peer, channelIndex: channel, text: "Sender: Same",
                             senderTimestamp: date ?? timestamp, isOutgoing: false)
        }
        let direct = incoming(prefix)
        context.insert(direct)
        let key = prefix + String(repeating: "0", count: 52)
        #expect(MessagingCenter.isReplay(incoming(key), in: context))
        direct.peerPublicKeyHex = key
        let channel = incoming(nil, channel: 1)
        channel.channelFingerprint = Data([1])
        context.insert(channel)
        try context.save()
        #expect(MessagingCenter.isReplay(incoming(prefix), in: context))
        #expect(!MessagingCenter.isReplay(incoming(prefix + String(repeating: "1", count: 52)), in: context))
        #expect(!MessagingCenter.isReplay(incoming(key, profile: "other"), in: context))
        #expect(!MessagingCenter.isReplay(incoming(key, date: timestamp.addingTimeInterval(1)), in: context))
        let other = incoming(nil, channel: 1)
        other.channelFingerprint = Data([2])
        #expect(!MessagingCenter.isReplay(other, in: context))
        other.channelFingerprint = Data([1])
        #expect(MessagingCenter.isReplay(other, in: context))
        other.channelIndex = 2
        #expect(!MessagingCenter.isReplay(other, in: context))
        direct.senderTimestamp = Date(timeIntervalSince1970: 0)
        #expect(!MessagingCenter.isReplay(incoming(key, date: direct.senderTimestamp), in: context))
    }

    @Test("Detaching before a queued send runs leaves a retryable row and no radio write")
    func interrupted() async throws {
        let db = try store()
        let transport = MockTransport()
        let session = MeshCoreSession(transport: transport)
        let center = MessagingCenter(modelContext: db.mainContext)
        center.attach(session: session, deviceProfileID: "p", selfName: "Lab")
        let row = try #require(center.sendChannel(text: "Test", channelIndex: 1))
        center.detach()
        #expect(row.deliveryStatus == .failed)
        await Task.yield()
        #expect(await transport.sentData.isEmpty)
        let reopened = try #require(ModelContext(db).fetch(FetchDescriptor<PersistedMessage>()).first)
        #expect(reopened.deliveryStatus == .failed)
    }
}

#if os(macOS)
import AppKit

@MainActor
@Suite("Mac composer submission")
struct MacComposerSubmissionTests {
    private func key(_ code: UInt16, repeating: Bool = false) throws -> NSEvent {
        let character = code == 76 ? "\u{3}" : "\r"
        return try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: code == 76 ? .numericPad : [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: repeating, keyCode: code
        ))
    }

    @Test(arguments: [UInt16(36), 76])
    func repeatedPressCannotSendNextDraft(_ code: UInt16) throws {
        let editor = ReturnSendingTextView()
        var count = 0
        editor.onSend = { count += 1; return true }
        editor.string = "first"
        editor.keyDown(with: try key(code))
        #expect(count == 1)
        #expect(editor.string.isEmpty)
        editor.string = "next"
        editor.keyDown(with: try key(code, repeating: true))
        #expect(count == 1)
        #expect(editor.string == "next")
        editor.keyDown(with: try key(code))
        #expect(count == 2)
        #expect(editor.string.isEmpty)
    }

    @Test(arguments: [UInt16(36), 76])
    func rejectedSendKeepsExactBytes(_ code: UInt16) throws {
        let editor = ReturnSendingTextView()
        var count = 0
        editor.onSend = { count += 1; return false }
        let original = "cafe\u{301}  📡"
        editor.string = original
        editor.keyDown(with: try key(code))
        editor.keyDown(with: try key(code, repeating: true))
        #expect(count == 1)
        #expect(editor.string.utf8.elementsEqual(original.utf8))
    }
}
#endif
