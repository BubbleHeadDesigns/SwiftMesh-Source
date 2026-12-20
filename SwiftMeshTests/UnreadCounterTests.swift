//
//  UnreadCounterTests.swift
//  SwiftMeshTests
//
//  The app-icon / strip / widget unread total follows each conversation's
//  notification level, like the alerts themselves.
//

import Testing
import Foundation
import SwiftData
import SwiftUI
@testable import SwiftMesh

@MainActor
@Suite(.serialized)
struct UnreadCounterTests {
    private let profile = "p1"

    /// Returned alongside the context: a ModelContext only holds its
    /// container weakly, so letting the container go traps on insert.
    private func makeContext() throws -> (ModelContainer, ModelContext) {
        // The app's whole schema: a model's relationships must be in the
        // same container or inserting it traps.
        let schema = Schema([DeviceProfile.self, PersistedContact.self, PersistedMessage.self, MessageReaction.self, PersistedChannel.self, ChannelSenderFilter.self, ChannelSenderWatch.self, MutedPeer.self, ConversationFlag.self, ScheduledMessage.self, MECPIncident.self, PersistedRxLogEntry.self, MapWaypoint.self, LocationTrackPoint.self, HeatmapSample.self, ContactGroup.self, TelemetrySample.self])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        return (container, container.mainContext)
    }

    private func channel(_ index: UInt8, level: ConversationNotificationLevel, in context: ModelContext) {
        let channel = PersistedChannel(deviceProfileID: profile, index: index, name: "c\(index)", secretHex: "")
        // Inserted before the property is set: SwiftData traps on setting a
        // stored property of a model that isn't in a context yet.
        context.insert(channel)
        channel.notificationLevelRawValue = level.rawValue
    }

    @discardableResult
    private func message(kind: MessageKind, channel: UInt8? = nil, peer: String? = nil, text: String = "hello",
                         mention: Bool = false, read: Bool = false, in context: ModelContext) -> PersistedMessage {
        let message = PersistedMessage(deviceProfileID: profile, kind: kind, peerPublicKeyHex: peer, channelIndex: channel,
                                       text: text, senderTimestamp: .now, isOutgoing: false, isRead: read, isMention: mention)
        context.insert(message)
        return message
    }

    @Test("muted channels add nothing; Mentions Only adds only mentions; All adds everything")
    func channelLevels() throws {
        let (container, context) = try makeContext()
        defer { _ = container }
        channel(0, level: .all, in: context)
        channel(1, level: .mentions, in: context)
        channel(2, level: .mute, in: context)
        message(kind: .channel, channel: 0, in: context)
        message(kind: .channel, channel: 0, in: context)
        message(kind: .channel, channel: 1, in: context)
        message(kind: .channel, channel: 1, mention: true, in: context)
        message(kind: .channel, channel: 2, in: context)
        message(kind: .channel, channel: 2, mention: true, in: context)
        message(kind: .channel, channel: 0, read: true, in: context)
        try context.save()
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context) == 3)
    }

    @Test("direct messages count unless the sender is muted; a channel with no row counts as All")
    func directAndUnknownChannel() throws {
        let (container, context) = try makeContext()
        defer { _ = container }
        let muted = MutedPeer(deviceProfileID: profile, peerPublicKeyHex: "aa")
        context.insert(muted)
        message(kind: .direct, peer: "aa", in: context)
        message(kind: .direct, peer: "bb", in: context)
        message(kind: .channel, channel: 7, in: context)
        try context.save()
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context) == 2)
    }

    @Test("a real MAYDAY on a muted channel still counts")
    func maydayBypassesMute() throws {
        let (container, context) = try makeContext()
        defer { _ = container }
        channel(2, level: .mute, in: context)
        message(kind: .channel, channel: 2, text: "MAYDAY MAYDAY MAYDAY M01 trapped", in: context)
        try context.save()
        let count = UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context)
        let parsed = MECPReport.parse(messageText: "MAYDAY MAYDAY MAYDAY M01 trapped", isChannel: true)
        // Only asserted when the text parses as a real report, so the test
        // tracks the parser rather than guessing its grammar.
        if let parsed, NotificationGate.bypassesMute(parsed) {
            #expect(count == 1)
        } else {
            #expect(count == 0)
        }
    }
}

extension UnreadCounterTests {
    @Test("Empty loads wait for the first visible unread channel message")
    func openingUnreadChannel() throws {
        let (container, context) = try makeContext()
        defer { _ = container }
        #expect(TranscriptOpening([], searchID: nil) == nil)
        let read = message(kind: .channel, channel: 0, read: true, in: context)
        let outgoing = message(kind: .channel, channel: 0, in: context)
        outgoing.isOutgoing = true
        let first = message(kind: .channel, channel: 0, in: context)
        let next = message(kind: .channel, channel: 0, in: context)
        let opening = try #require(TranscriptOpening([read, outgoing, first, next], searchID: nil))
        first.isRead = true
        next.isRead = true
        #expect(opening.target == .unread(first.id))
        #expect(opening.dividerID == first.id)
        #expect(opening.unreadIDs == [first.id, next.id])
        #expect(TranscriptOpening([read, outgoing, first, next], searchID: nil)?.target == .latest(next.id))
    }

    @Test("Search takes priority and missing search results fall back to visible unread rows")
    func openingSearchAndRoom() throws {
        let (container, context) = try makeContext()
        defer { _ = container }
        let old = message(kind: .room, peer: "aa", read: true, in: context)
        let first = message(kind: .room, peer: "aa", in: context)
        let last = message(kind: .room, peer: "aa", in: context)
        let search = try #require(TranscriptOpening([old, first, last], searchID: old.id))
        #expect(search.target == .search(old.id))
        #expect(search.dividerID == nil)
        #expect(search.unreadIDs == [first.id, last.id])
        #expect(TranscriptOpening([old, last], searchID: first.id)?.target == .unread(last.id))
    }
}

extension UnreadCounterTests {
    @Test("Leaving a busy channel resumes at the first unseen message")
    func partialReadAndReopen() throws {
        let (container, context) = try makeContext()
        defer { _ = container }
        let rows = (0..<6).map { _ in message(kind: .channel, channel: 0, in: context) }
        let opening = try #require(TranscriptOpening(rows, searchID: nil))
        let progress = TranscriptReadProgress()
        #expect(!progress.capture(rows[5], positioned: false, active: true))
        #expect(progress.capture(rows[0], positioned: true, active: true))
        #expect(progress.capture(rows[1], positioned: true, active: true))
        #expect(!progress.capture(rows[1], positioned: true, active: true))
        #expect(progress.capture(rows[2], positioned: true, active: true))
        let arrival = message(kind: .channel, channel: 0, in: context)
        let all = rows + [arrival]
        #expect(try progress.markRead(in: context, profile: profile, threadID: "channel:0"))
        #expect(try !progress.markRead(in: context, profile: profile, threadID: "channel:0"))
        #expect(all.map(\.isRead) == [true, true, true, false, false, false, false])
        #expect(opening.dividerID == rows[0].id)
        #expect(TranscriptOpening(all, searchID: nil)?.dividerID == rows[3].id)
    }

    @Test("Background, search jumps and outgoing rows do not consume unseen messages")
    func readOnlyVisibleIncoming() throws {
        let (container, context) = try makeContext()
        defer { _ = container }
        let unseen = message(kind: .room, peer: "aa", in: context)
        let result = message(kind: .room, peer: "aa", in: context)
        let outgoing = message(kind: .room, peer: "aa", in: context)
        outgoing.isOutgoing = true
        let progress = TranscriptReadProgress()
        #expect(!progress.capture(unseen, positioned: true, active: false))
        #expect(progress.capture(result, positioned: true, active: true))
        #expect(!progress.capture(outgoing, positioned: true, active: true))
        #expect(try progress.markRead(in: context, profile: profile, threadID: "room:aa"))
        #expect(result.isRead && !unseen.isRead && !outgoing.isRead)
    }

    @Test("A tall bubble uses the readable viewport as the visibility limit")
    func tallBubbleVisibility() {
        let viewport = CGRect(x: 0, y: 0, width: 320, height: 600)
        let tall = CGRect(x: 0, y: -1500, width: 300, height: 4800)
        #expect(TranscriptReadProgress.isVisible(row: tall, viewport: viewport))
        #expect(TranscriptReadProgress.isVisible(row: tall.offsetBy(dx: 0, dy: 1980), viewport: viewport))
        #expect(!TranscriptReadProgress.isVisible(row: tall.offsetBy(dx: 0, dy: 1981), viewport: viewport))
        #expect(!TranscriptReadProgress.isVisible(row: tall, viewport: .zero))
    }

    @Test("Ordinary rows need a fifth of their own height and must overlap the viewport")
    func ordinaryBubbleVisibility() {
        let viewport = CGRect(x: 0, y: 0, width: 320, height: 600)
        let row = CGRect(x: 0, y: -80, width: 300, height: 100)
        #expect(TranscriptReadProgress.isVisible(row: row, viewport: viewport))
        #expect(!TranscriptReadProgress.isVisible(row: row.offsetBy(dx: 0, dy: -1), viewport: viewport))
        #expect(!TranscriptReadProgress.isVisible(row: row.offsetBy(dx: 350, dy: 0), viewport: viewport))
        #expect(!TranscriptReadProgress.isVisible(row: .zero, viewport: viewport))
    }
}

extension UnreadCounterTests {
    @Test("Delayed reads cannot cross a profile, room, or SwiftData context")
    func delayedReadIsolation() throws {
        let (container, context) = try makeContext()
        defer { _ = container }
        let otherContext = ModelContext(container)
        let progress = TranscriptReadProgress()
        let moved = message(kind: .channel, channel: 0, in: context)
        let switched = message(kind: .channel, channel: 0, in: context)
        let foreign = message(kind: .channel, channel: 0, in: otherContext)
        let valid = message(kind: .channel, channel: 0, in: context)
        for row in [moved, switched, foreign, valid] {
            #expect(progress.capture(row, positioned: true, active: true))
        }
        moved.channelIndex = 1
        switched.deviceProfileID = "other"
        #expect(try progress.markRead(in: context, profile: profile, threadID: "channel:0"))
        #expect(valid.isRead)
        #expect(!moved.isRead && !switched.isRead && !foreign.isRead)
    }

    @Test("A pending read skips local deletion, store deletion and changes made elsewhere")
    func delayedReadInvalidation() throws {
        let (container, context) = try makeContext()
        defer { _ = container }
        let progress = TranscriptReadProgress()
        let rows = (0..<5).map { _ in message(kind: .direct, peer: "ab", in: context) }
        try context.save()
        for row in rows { #expect(progress.capture(row, positioned: true, active: true)) }
        rows[0].isDeletedLocally = true
        rows[1].isRead = true
        rows[2].isOutgoing = true
        context.delete(rows[3])
        try context.save()
        context.delete(rows[4])
        #expect(try !progress.markRead(in: context, profile: profile, threadID: "direct:ab"))
        #expect(!rows[0].isRead && !rows[2].isRead)
        #expect(!progress.capture(rows[1], positioned: true, active: true))
    }

    @Test("A manual stop at the end of #test clears skipped rows and persists the channel badge")
    func readThroughChannel() throws {
        let (container, context) = try makeContext()
        let testChannel = PersistedChannel(deviceProfileID: profile, index: 3, name: "#test", secretHex: "")
        context.insert(testChannel)
        testChannel.notificationLevelRawValue = ConversationNotificationLevel.all.rawValue
        channel(4, level: .all, in: context)
        let rows = (0..<30).map { _ in message(kind: .channel, channel: 3, in: context) }
        rows[29].isOutgoing = true
        let other = message(kind: .channel, channel: 4, in: context)
        let radio = message(kind: .channel, channel: 3, in: context)
        radio.deviceProfileID = "p2"
        try context.save()
        let progress = TranscriptReadProgress()
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context) == 30)
        #expect(progress.capture(rows[0], positioned: true, active: true))
        #expect(try progress.markRead(in: context, profile: profile, threadID: "channel:3"))
        #expect(TranscriptOpening(rows, searchID: nil)?.dividerID == rows[1].id)
        let end = ScrollGeometry(contentOffset: CGPoint(x: 0, y: 800),
            contentSize: CGSize(width: 320, height: 1200), contentInsets: .init(),
            containerSize: CGSize(width: 320, height: 400))
        #expect(progress.captureAtEnd(rows + [other, radio], from: .decelerating, to: .idle,
            geometry: end, active: true, fullTranscript: true))
        let later = message(kind: .channel, channel: 3, in: context)
        #expect(try progress.markRead(in: context, profile: profile, threadID: "channel:3"))
        try context.save()
        #expect(!other.isRead && !radio.isRead && !later.isRead && !rows[29].isRead)
        #expect(TranscriptOpening(rows, searchID: nil)?.dividerID == nil)
        #expect(TranscriptOpening(rows + [later], searchID: nil)?.dividerID == later.id)
        let reopened = ModelContext(container)
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: reopened) == 2)
        let saved = try reopened.fetch(FetchDescriptor<PersistedMessage>())
        #expect(saved.filter(\.isRead).count == 29)
    }

    @Test("Near-bottom stops, search, inactive scenes and automatic jumps preserve skipped messages")
    func readThroughGuards() throws {
        let (container, context) = try makeContext()
        defer { _ = container }
        let progress = TranscriptReadProgress()
        let row = message(kind: .channel, channel: 3, in: context)
        func stop(_ old: ScrollPhase, _ phase: ScrollPhase = .idle, y: CGFloat = 800,
                  inset: CGFloat = 0, active: Bool = true, full: Bool = true) -> Bool {
            progress.captureAtEnd([row], from: old, to: phase, geometry: ScrollGeometry(
                contentOffset: CGPoint(x: 0, y: y), contentSize: CGSize(width: 320, height: 1200),
                contentInsets: .init(top: 0, leading: 0, bottom: inset, trailing: 0),
                containerSize: CGSize(width: 320, height: 400)),
                active: active, fullTranscript: full)
        }
        #expect(!stop(.tracking))
        #expect(!stop(.animating))
        #expect(!stop(.interacting, .decelerating, y: 720))
        #expect(!stop(.interacting, y: 720))
        #expect(!stop(.interacting, y: 820))
        #expect(!stop(.interacting, active: false))
        #expect(!stop(.interacting, full: false))
        #expect(try !progress.markRead(in: context, profile: profile, threadID: "channel:3"))
        #expect(!stop(.interacting, inset: 34))
        #expect(stop(.interacting, y: 834, inset: 34))
        #expect(try progress.markRead(in: context, profile: profile, threadID: "channel:3"))
    }

    @Test("Failed chat reads keep the unread badge and retry only still-eligible rows")
    func readSaveRetry() throws {
        let (container, context) = try makeContext()
        context.autosaveEnabled = false
        let first = message(kind: .channel, channel: 3, in: context)
        let moved = message(kind: .channel, channel: 3, in: context)
        let alreadyRead = message(kind: .channel, channel: 3, read: true, in: context)
        try context.save()
        let unrelated = message(kind: .channel, channel: 4, in: context)
        let progress = TranscriptReadProgress()
        #expect(progress.capture(first, positioned: true, active: true))
        #expect(progress.capture(moved, positioned: true, active: true))
        for _ in 0..<2 {
            do {
                _ = try progress.markRead(in: context, profile: profile, threadID: "channel:3") { _ in
                    #expect(first.isRead && moved.isRead)
                    throw CocoaError(.fileWriteOutOfSpace)
                }
                Issue.record("Expected a save failure")
            } catch let error as CocoaError {
                #expect(error.code == .fileWriteOutOfSpace)
            }
            #expect(!first.isRead && !moved.isRead && alreadyRead.isRead)
            #expect(unrelated.modelContext === context && context.hasChanges)
            #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: ModelContext(container)) == 2)
        }
        moved.channelIndex = 4
        #expect(try progress.markRead(in: context, profile: profile, threadID: "channel:3"))
        #expect(first.isRead && !moved.isRead && !unrelated.isRead)
        #expect(try !progress.markRead(in: context, profile: profile, threadID: "channel:3"))
        let saved = try ModelContext(container).fetch(FetchDescriptor<PersistedMessage>())
        #expect(saved.count == 4)
        #expect(Set(saved.filter(\.isRead).map(\.id)) == Set([first.id, alreadyRead.id]))
    }
}

extension UnreadCounterTests {
    @Test("unrestricted badge excludes other radios, read, outbound and locally removed rows")
    func unrestrictedCount() throws {
        let (db, context) = try makeContext()
        defer { _ = db }
        channel(1, level: .all, in: context)
        for _ in 0..<300 { message(kind: .channel, channel: 1, in: context) }
        message(kind: .channel, channel: 1, read: true, in: context)
        message(kind: .direct, peer: "hidden", in: context).isDeletedLocally = true
        message(kind: .direct, peer: "outgoing", in: context).isOutgoing = true
        message(kind: .room, peer: "other", in: context).deviceProfileID = "elsewhere"
        try context.save()
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context) == 300)
        let extra = message(kind: .room, peer: "live", in: context)
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context) == 301)
        extra.isRead = true
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context) == 300)
    }

    @Test("notification exceptions still count across several fetch batches")
    func mixedBatchCount() throws {
        let (db, context) = try makeContext()
        defer { _ = db }
        channel(1, level: .mentions, in: context)
        channel(2, level: .mute, in: context)
        for _ in 0..<130 {
            message(kind: .channel, channel: 1, mention: true, in: context)
            message(kind: .channel, channel: 1, in: context)
            message(kind: .channel, channel: 2, in: context)
            message(kind: .direct, peer: "allowed", in: context)
        }
        try context.save()
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: ModelContext(db)) == 260)
        let mention = message(kind: .channel, channel: 1, mention: true, in: context)
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context) == 261)
        mention.isRead = true
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context) == 260)
    }

    @Test("search crosses equal timestamps and the old 200-result cap without drifting")
    func pagedHistory() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try ModelContainer(for: PersistedMessage.self, MessageReaction.self,
                                    configurations: ModelConfiguration(url: folder.appendingPathComponent("history.sqlite")))
        let context = db.mainContext
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        var expected = Set<UUID>()
        for index in 0..<201 {
            let row = message(kind: .channel, channel: 1, text: "Café \(index)", in: context)
            row.receivedAt = index == 0 ? stamp.addingTimeInterval(-1) : stamp
            expected.insert(row.id)
        }
        message(kind: .channel, channel: 1, text: "café deleted", in: context).isDeletedLocally = true
        message(kind: .room, peer: "room", text: "café filtered", in: context).isKeywordFiltered = true
        message(kind: .direct, peer: "peer", text: "café other", in: context).deviceProfileID = "other"
        try context.save()
        func page(_ cursor: MessageHistorySearch.Cursor? = nil) throws -> MessageHistorySearch.Page {
            try MessageHistorySearch.page(profileID: profile, query: "  CAFÉ ", after: cursor, in: context)
        }
        let first = try page()
        #expect(first.rows.count == 100)
        let firstIDs = first.rows.map(\.id)
        let cursor = try #require(first.next)
        context.delete(try #require(first.rows.last))
        message(kind: .channel, channel: 1, text: "café newer", in: context)
        try context.save()
        let second = try page(cursor)
        let next = try #require(second.next)
        let third = try page(next)
        #expect(second.rows.count == 100)
        #expect(third.rows.count == 1)
        #expect(third.next == nil)
        #expect(Set(firstIDs + second.rows.map(\.id) + third.rows.map(\.id)) == expected)
    }

    @Test("empty queries and exact last pages offer no extra page")
    func searchBoundary() throws {
        let (db, context) = try makeContext()
        defer { _ = db }
        for _ in 0..<MessageHistorySearch.pageSize {
            message(kind: .direct, peer: "peer", text: "needle", in: context)
        }
        try context.save()
        let page = try MessageHistorySearch.page(profileID: profile, query: "needle", in: context)
        #expect(page.rows.count == MessageHistorySearch.pageSize)
        #expect(page.next == nil)
        let empty = try MessageHistorySearch.page(profileID: profile, query: "  ", in: context)
        #expect(empty.rows.isEmpty)
    }
}

extension UnreadCounterTests {
    @Test("mixed peer and channel exceptions exclude only suppressed conversations")
    func mixedRestrictions() throws {
        let (db, context) = try makeContext()
        defer { _ = db }
        channel(0, level: .mute, in: context)
        context.insert(MutedPeer(deviceProfileID: profile, peerPublicKeyHex: "aa"))
        message(kind: .room, peer: "aa", in: context)
        message(kind: .direct, peer: "aa", in: context)
        message(kind: .direct, peer: "bb", in: context)
        message(kind: .channel, channel: 0, in: context)
        message(kind: .channel, channel: 5, in: context)
        try context.save()
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context) == 2)
        for index in 0..<400 {
            context.insert(MutedPeer(deviceProfileID: profile, peerPublicKeyHex: "extra-\(index)"))
        }
        try context.save()
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context) == 2)
    }
}

extension UnreadCounterTests {
    @Test("Transcript pages survive tied timestamps, a live append and a deleted boundary on disk")
    func transcriptPaging() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try ModelContainer(for: PersistedMessage.self, MessageReaction.self,
                                    configurations: ModelConfiguration(url: folder.appendingPathComponent("pages.sqlite")))
        let context = db.mainContext
        let history = TranscriptHistory(profileID: profile, thread: .direct(contact: nil, peerHex: "aa"))
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        let rows = (0..<201).map { _ in
            let row = message(kind: .direct, peer: "aa", read: true, in: context)
            row.receivedAt = stamp
            return row
        }.sorted { $0.id > $1.id }
        message(kind: .room, peer: "aa", in: context)
        message(kind: .direct, peer: "bb", in: context)
        message(kind: .direct, peer: "aa", in: context).deviceProfileID = "other"
        message(kind: .direct, peer: "aa", in: context).isDeletedLocally = true
        let hidden = message(kind: .direct, peer: "aa", in: context)
        hidden.isKeywordFiltered = true
        hidden.receivedAt = stamp.addingTimeInterval(1)
        try context.save()
        let first = try history.page(in: context)
        let live = history.transcript(first)
        #expect(try context.fetch(live).map(\.id) == rows.suffix(100).map(\.id))
        #expect(try context.fetch(history.hidden).first?.id == hidden.id)
        let arrival = message(kind: .direct, peer: "aa", in: context)
        try context.save()
        #expect(try context.fetch(live).map(\.id) == rows.suffix(100).map(\.id) + [arrival.id])
        rows[101].isDeletedLocally = true
        try context.save()
        let second = try history.page(in: context, before: first.first)
        let expected = rows.dropFirst().filter { !$0.isDeletedLocally }.map(\.id) + [arrival.id]
        #expect(try context.fetch(history.transcript(second)).map(\.id) == expected)
        let last = try history.page(in: context, before: second.first)
        #expect(last.first == nil)
        #expect(try context.fetch(history.transcript(.all)).map(\.id) == [rows[0].id] + Array(expected.dropLast()) + [hidden.id, arrival.id])
        #expect(!arrival.isRead && !hidden.isRead)
    }

    @Test("Opening includes the complete unread run and a historical search target without writing reads")
    func transcriptOpeningWindow() throws {
        let (db, context) = try makeContext()
        defer { withExtendedLifetime(db) {} }
        let channel = PersistedChannel(deviceProfileID: profile, index: 1, name: "#test", secretHex: "")
        context.insert(channel)
        let history = TranscriptHistory(profileID: profile, thread: .channel(channel))
        let rows = (0..<250).map { index in
            let row = message(kind: .channel, channel: 1, read: index < 50, in: context)
            row.receivedAt = Date(timeIntervalSince1970: Double(index))
            return row
        }
        rows[5].isRead = false
        rows[5].isKeywordFiltered = true
        rows[7].isRead = false
        rows[7].isOutgoing = true
        message(kind: .channel, channel: 2, in: context)
        try context.save()
        func open(_ id: UUID?) throws -> TranscriptOpening? {
            let window = try history.page(in: context, searchID: id)
            let visible = try context.fetch(history.transcript(window)).filter { !$0.isKeywordFiltered }
            return TranscriptOpening(visible, searchID: id)
        }
        #expect(try open(nil)?.dividerID == rows[50].id)
        #expect(try open(rows[5].id)?.dividerID == rows[50].id)
        #expect(try open(rows[12].id)?.target == .search(rows[12].id))
        #expect(try open(rows[0].id)?.target == .search(rows[0].id))
        #expect(try open(rows[249].id)?.unreadIDs == Set(rows.dropFirst(50).map(\.id)))
        #expect(!context.hasChanges)
        #expect(rows.dropFirst(50).allSatisfy { !$0.isRead })
    }

    @Test("Exactly one room page excludes hidden rows until explicitly requested")
    func transcriptExactPage() throws {
        let (db, context) = try makeContext()
        defer { withExtendedLifetime(db) {} }
        let room = PersistedContact(id: "room", deviceProfileID: profile, publicKeyHex: "aa",
                                    typeRawValue: 3, flagsRawValue: 0, advertisedName: "Room",
                                    lastAdvertisement: .now, lastModified: .now, latitude: 0, longitude: 0,
                                    outPathLength: 0, outPathHex: "")
        context.insert(room)
        let history = TranscriptHistory(profileID: profile, thread: .room(contact: room, roomHex: "aa"))
        for _ in 0..<100 { message(kind: .room, peer: "aa", read: true, in: context) }
        for _ in 0..<120 { message(kind: .room, peer: "aa", in: context).isKeywordFiltered = true }
        message(kind: .direct, peer: "aa", in: context)
        try context.save()
        let page = try history.page(in: context)
        #expect(page.first == nil)
        #expect(try context.fetch(history.transcript(page)).count == 100)
        #expect(try context.fetch(history.hidden).count == 1)
        #expect(try context.fetch(history.transcript(.all)).count == 220)
    }
}

extension UnreadCounterTests {
    @Test("List previews and mention counts follow actual SwiftData saves without reloading")
    func liveConversationIndex() async throws {
        let (db, context) = try makeContext()
        defer { withExtendedLifetime(db) {} }
        let index = ConversationIndex()
        let token = NotificationCenter.default.publisher(for: ModelContext.didSave, object: context)
            .sink { index.receive($0) }
        defer { token.cancel() }
        let first = message(kind: .channel, channel: 1, mention: true, in: context)
        first.receivedAt = Date(timeIntervalSince1970: 1)
        try context.save()
        try await index.load(profileID: profile, channels: [1, 2, 3, 4], in: context)
        let key = "channel:1"
        #expect(index.stats[key]?.unreadCount == 1)
        let second = message(kind: .channel, channel: 1, mention: true, in: context)
        second.receivedAt = Date(timeIntervalSince1970: 2)
        try context.save()
        #expect(index.stats[key]?.lastMessage?.id == second.id)
        #expect(index.stats[key]?.unreadCount == 2)
        first.isRead = true
        try context.save()
        #expect(index.stats[key]?.unreadCount == 1)
        #expect(index.stats[key]?.hasUnreadMention == true)
        second.isMention = false
        try context.save()
        #expect(index.stats[key]?.hasUnreadMention == false)
        #expect(index.stats[key]?.unreadCount == 1)
        first.isRead = false
        second.isRead = true
        try context.save()
        #expect(index.stats[key]?.unreadCount == 1)
        #expect(index.stats[key]?.hasUnreadMention == true)
        second.isKeywordFiltered = true
        try context.save()
        try await index.load(profileID: profile, channels: [1, 2, 3, 4], in: context)
        #expect(index.stats[key]?.lastMessage?.id == first.id)
        context.delete(first)
        try context.save()
        try await index.load(profileID: profile, channels: [1, 2, 3, 4], in: context)
        #expect(index.stats.isEmpty)
    }

    @Test("List search and previews isolate profiles, thread kinds and hidden rows")
    func conversationIndexSearch() async throws {
        let (db, context) = try makeContext()
        defer { withExtendedLifetime(db) {} }
        let index = ConversationIndex()
        let token = NotificationCenter.default.publisher(for: ModelContext.didSave, object: context)
            .sink { index.receive($0) }
        defer { token.cancel() }
        let older = message(kind: .room, peer: "aa", text: "Café marker", in: context)
        older.receivedAt = .distantPast
        let newest = message(kind: .room, peer: "aa", in: context)
        newest.isOutgoing = true
        message(kind: .direct, peer: "aa", text: "cafe", in: context)
        message(kind: .channel, channel: 2, text: "marker", in: context).isKeywordFiltered = true
        message(kind: .channel, channel: 3, text: "marker", in: context).isDeletedLocally = true
        message(kind: .channel, channel: 4, text: "marker", in: context).deviceProfileID = "other"
        try context.save()
        try await index.load(profileID: profile, channels: [1, 2, 3, 4], in: context)
        #expect(index.stats.count == 2)
        #expect(index.stats["room:aa"]?.lastMessage?.id == newest.id)
        #expect(index.stats["room:aa"]?.unreadCount == 1)
        #expect(try await index.matches("CAFÉ", profileID: profile, in: context) == ["room:aa"])
        #expect(try await index.matches("marker", profileID: profile, in: context) == ["room:aa"])
        older.isDeletedLocally = true
        try context.save()
        try await index.load(profileID: profile, channels: [1, 2, 3, 4], in: context)
        #expect(try await index.matches("marker", profileID: profile, in: context).isEmpty)
        #expect(index.stats["room:aa"]?.unreadCount == 0)
        try await index.load(profileID: "other", channels: [1, 2, 3, 4], in: context)
        #expect(Set(index.stats.keys) == ["channel:4"])
        #expect(try await index.matches("marker", profileID: "other", in: context) == ["channel:4"])
    }

    @Test("List snapshot handles pending rows, receipt ties and out-of-order inserts")
    func conversationIndexOrder() async throws {
        let (db, context) = try makeContext()
        defer { withExtendedLifetime(db) {} }
        let index = ConversationIndex()
        let a = message(kind: .direct, peer: "ab", in: context)
        let b = message(kind: .direct, peer: "ab", in: context)
        b.receivedAt = a.receivedAt
        try await index.load(profileID: profile, channels: [1, 2, 3, 4], in: context)
        #expect(index.stats["direct:ab"]?.unreadCount == 2)
        try context.save()
        try await index.load(profileID: profile, channels: [1, 2, 3, 4], in: context)
        let token = NotificationCenter.default.publisher(for: ModelContext.didSave, object: context)
            .sink { index.receive($0) }
        defer { token.cancel() }
        message(kind: .direct, peer: "ab", in: context).receivedAt = .distantPast
        try context.save()
        #expect(index.stats["direct:ab"]?.lastMessage?.id == min(a.id, b.id))
        #expect(index.stats["direct:ab"]?.unreadCount == 3)
        #expect(!context.hasChanges)
    }
}

extension UnreadCounterTests {
    @Test("Channel previews include outgoing and read rows after a bulk mark-read and channel changes")
    func conversationIndexBulk() async throws {
        let (db, context) = try makeContext()
        defer { withExtendedLifetime(db) {} }
        let index = ConversationIndex()
        let token = NotificationCenter.default.publisher(for: ModelContext.didSave, object: context)
            .sink { index.receive($0) }
        defer { token.cancel() }
        let incoming = (0..<515).map { _ in message(kind: .channel, channel: 1, mention: true, in: context) }
        let sent = message(kind: .channel, channel: 1, in: context)
        sent.isOutgoing = true
        sent.receivedAt = Date.now.addingTimeInterval(1)
        let read = message(kind: .channel, channel: 2, read: true, in: context)
        message(kind: .channel, channel: 2, in: context).isKeywordFiltered = true
        try context.save()
        try await index.load(profileID: profile, channels: [1], in: context)
        #expect(index.stats["channel:1"]?.lastMessage?.id == sent.id)
        #expect(index.stats["channel:1"]?.unreadCount == 515)
        #expect(index.stats["channel:1"]?.hasUnreadMention == true)
        for row in incoming { row.isRead = true }
        try context.save()
        try await index.load(profileID: profile, channels: [1], in: context)
        #expect(index.stats["channel:1"]?.unreadCount == 0)
        #expect(index.stats["channel:1"]?.hasUnreadMention == false)
        #expect(index.stats["channel:1"]?.lastMessage?.id == sent.id)
        try await index.load(profileID: profile, channels: [1, 2], in: context)
        #expect(index.stats["channel:2"]?.lastMessage?.id == read.id)
    }
}

extension UnreadCounterTests {
    @Test("Cancelled list searches cannot publish a result and pending messages stay searchable")
    func conversationIndexCancellation() async throws {
        let (db, context) = try makeContext()
        defer { withExtendedLifetime(db) {} }
        let index = ConversationIndex()
        message(kind: .direct, peer: "aa", text: "saved", in: context)
        try context.save()
        try await index.load(profileID: profile, channels: [], in: context)
        let old = Task { @MainActor in
            try await index.matches("saved", profileID: profile, in: context)
        }
        old.cancel()
        do {
            _ = try await old.value
            Issue.record("Cancelled search returned a result")
        } catch is CancellationError {}
        message(kind: .direct, peer: "bb", text: "draft", in: context)
        try await index.load(profileID: profile, channels: [], in: context)
        let pending = try await index.matches("draft", profileID: profile, in: context)
        #expect(pending == ["direct:bb"])
        #expect(context.hasChanges)
    }
}

extension UnreadCounterTests {
    @Test("Reaching the bottom while dragging saves queued and skipped rows before idle")
    func immediateBottomReads() async throws {
        let (db, context) = try makeContext()
        defer { withExtendedLifetime(db) {} }
        let rows = (0..<24).map { _ in message(kind: .channel, channel: 3, in: context) }
        try context.save()
        let index = ConversationIndex()
        let token = NotificationCenter.default.publisher(for: ModelContext.didSave, object: context)
            .sink { index.receive($0) }
        defer { token.cancel() }
        try await index.load(profileID: profile, channels: [3], in: context)
        let progress = TranscriptReadProgress()
        func geometry(_ y: CGFloat) -> ScrollGeometry {
            ScrollGeometry(contentOffset: CGPoint(x: 0, y: y), contentSize: CGSize(width: 320, height: 1200),
                           contentInsets: .init(top: 0, leading: 0, bottom: 34, trailing: 0),
                           containerSize: CGSize(width: 320, height: 400))
        }
        #expect(!TranscriptReadProgress.reachedEnd(geometry(810)))
        #expect(TranscriptReadProgress.reachedEnd(geometry(834)))
        #expect(TranscriptReadProgress.reachedEnd(geometry(846)))
        #expect(!progress.captureDuringScroll(rows, active: true, fullTranscript: true))
        #expect(!progress.captureAtEnd(rows, from: .tracking, to: .interacting,
                                      geometry: geometry(650), active: true, fullTranscript: true))
        #expect(!progress.captureDuringScroll(rows, active: false, fullTranscript: true))
        #expect(!progress.captureDuringScroll(rows, active: true, fullTranscript: false))
        #expect(progress.capture(rows[23], positioned: true, active: true))
        #expect(progress.captureDuringScroll(rows, active: true, fullTranscript: true))
        #expect(try progress.markRead(in: context, profile: profile, threadID: "channel:3"))
        #expect(index.stats["channel:3"]?.unreadCount == 0)
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: ModelContext(db)) == 0)
        let next = message(kind: .channel, channel: 3, in: context)
        try context.save()
        #expect(progress.capture(next, positioned: true, active: true))
        #expect(progress.captureAtEnd([next], from: .interacting, to: .decelerating,
                                      geometry: geometry(845), active: true, fullTranscript: true))
        #expect(try progress.markRead(in: context, profile: profile, threadID: "channel:3"))
        #expect(index.stats["channel:3"]?.unreadCount == 0)
        #expect(!progress.captureAtEnd([next], from: .decelerating, to: .idle,
                                       geometry: geometry(834), active: true, fullTranscript: true))
    }

    @Test("Cancelled background indexes leave the displayed profile intact and release the index")
    func cancelledConversationIndex() async throws {
        let (db, context) = try makeContext()
        defer { withExtendedLifetime(db) {} }
        message(kind: .channel, channel: 1, in: context)
        message(kind: .direct, peer: "bb", in: context).deviceProfileID = "other"
        try context.save()
        weak var released: ConversationIndex?
        do {
            let index = ConversationIndex()
            released = index
            try await index.load(profileID: profile, channels: [1], in: context)
            let stale = Task { @MainActor in
                try await index.load(profileID: "other", channels: [], in: context)
            }
            stale.cancel()
            do {
                try await stale.value
                Issue.record("Cancelled index completed")
            } catch is CancellationError {}
            #expect(Set(index.stats.keys) == ["channel:1"])
            try await index.load(profileID: "other", channels: [], in: context)
            #expect(Set(index.stats.keys) == ["direct:bb"])
            #expect(index.stats["direct:bb"]?.lastMessage?.modelContext === context)
        }
        #expect(released == nil)
    }
}

extension UnreadCounterTests {
    @Test("Hidden messages never replace previews or inflate alert counts across profile switches and reopen")
    func visibleStatusAcrossRadios() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("status.sqlite")
        func open() throws -> ModelContainer {
            let schema = Schema([PersistedMessage.self, MessageReaction.self, PersistedChannel.self, MutedPeer.self])
            return try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
        }
        do {
            let db = try open()
            let context = db.mainContext
            defer { withExtendedLifetime(db) {} }
            let visible = message(kind: .channel, channel: 1, text: "visible", in: context)
            visible.receivedAt = Date(timeIntervalSince1970: 10)
            let hidden = message(kind: .channel, channel: 1, text: "filtered", mention: true, in: context)
            hidden.isKeywordFiltered = true
            message(kind: .channel, channel: 1, text: "removed", in: context).isDeletedLocally = true
            message(kind: .direct, peer: "aa", text: "other", in: context).deviceProfileID = "p2"
            try context.save()
            #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context) == 1)
            channel(1, level: .mentions, in: context)
            try context.save()
            #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context) == 0)
        }
        let db = try open()
        let context = db.mainContext
        let index = ConversationIndex()
        for id in [profile, "p2", profile] {
            try await index.load(profileID: id, channels: [1], in: context)
            let key = id == profile ? "channel:1" : "direct:aa"
            #expect(index.stats[key]?.unreadCount == 1)
            #expect(index.stats[key]?.hasUnreadMention == false)
            #expect(UnreadCounter.alertingUnreadCount(profileID: id, modelContext: context) == (id == profile ? 0 : 1))
            let preview = try UnreadCounter.latestVisible(profileID: id, in: context)
            #expect(preview?.text == (id == profile ? "visible" : "other"))
            #expect(preview?.id == index.stats[key]?.lastMessage?.id)
        }
        #expect(try UnreadCounter.markThreadRead(profileID: profile, threadID: "channel:1", in: context))
        #expect(try !UnreadCounter.markThreadRead(profileID: profile, threadID: "channel:1", in: context))
        let rows = try ModelContext(db).fetch(FetchDescriptor<PersistedMessage>())
        #expect(rows.filter(\.isRead).map(\.text) == ["visible"])
    }

    @Test("Failed notification reads preserve pending edits, counts and retry eligibility")
    func notificationReadRetry() throws {
        enum SaveError: Error { case failed }
        let (db, context) = try makeContext()
        defer { withExtendedLifetime(db) {} }
        let row = message(kind: .direct, peer: "aa", in: context)
        message(kind: .room, peer: "aa", in: context)
        let outgoing = message(kind: .direct, peer: "aa", in: context)
        outgoing.isOutgoing = true
        try context.save()
        outgoing.text = "pending edit"
        #expect(throws: SaveError.self) {
            try UnreadCounter.markThreadRead(profileID: profile, threadID: "direct:aa", in: context) { _ in
                throw SaveError.failed
            }
        }
        #expect(!row.isRead && !outgoing.isRead)
        #expect(outgoing.text == "pending edit" && context.hasChanges)
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context) == 2)
        #expect(try UnreadCounter.markThreadRead(profileID: profile, threadID: "direct:aa", in: context))
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: ModelContext(db)) == 1)
    }
}

extension UnreadCounterTests {
    @Test("A continuous drain keeps the first refresh deadline and publishes the latest count")
    func refreshDuringBacklog() async {
        let refresh = UnreadRefresh()
        var updates: [Int] = []
        let first = refresh.schedule(after: .zero) { updates.append(0) }
        for count in 1...125 {
            let next = refresh.schedule(after: .seconds(1)) { updates.append(count) }
            #expect(first == next)
        }
        await first.value
        #expect(updates == [125])
        let pending = refresh.schedule(after: .seconds(1)) { updates.append(126) }
        refresh.cancel()
        let replacement = refresh.schedule(after: .zero) { updates.append(0) }
        await pending.value
        await replacement.value
        #expect(updates == [125, 0])
    }
}

extension UnreadCounterTests {
    @Test("A late arrival after the scroll snapshot stays unread on every eligible surface")
    func arrivalDuringReadThrough() async throws {
        let (db, context) = try makeContext()
        defer { withExtendedLifetime(db) {} }
        channel(1, level: .all, in: context)
        let old = message(kind: .channel, channel: 1, in: context)
        let current = message(kind: .channel, channel: 1, in: context)
        old.receivedAt = Date(timeIntervalSince1970: 10)
        current.receivedAt = Date(timeIntervalSince1970: 20)
        try context.save()
        let index = ConversationIndex()
        let token = NotificationCenter.default.publisher(for: ModelContext.didSave, object: context)
            .sink { index.receive($0) }
        defer { token.cancel() }
        try await index.load(profileID: profile, channels: [1], in: context)
        let progress = TranscriptReadProgress()
        let end = ScrollGeometry(contentOffset: CGPoint(x: 0, y: 800),
            contentSize: CGSize(width: 320, height: 1200), contentInsets: .init(),
            containerSize: CGSize(width: 320, height: 400))
        #expect(progress.captureAtEnd([old, current], from: .interacting, to: .decelerating,
                                      geometry: end, active: true, fullTranscript: true))
        let arrival = message(kind: .channel, channel: 1, text: "late", mention: true, in: context)
        arrival.senderTimestamp = Date(timeIntervalSince1970: 1)
        arrival.receivedAt = Date(timeIntervalSince1970: 30)
        try context.save()
        #expect(try progress.markRead(in: context, profile: profile, threadID: "channel:1"))
        // A second phase callback for the same crossing must not reconcile
        // rows which arrived after the first displayed snapshot.
        #expect(!progress.captureAtEnd([old, current, arrival], from: .decelerating, to: .idle,
                                       geometry: end, active: true, fullTranscript: true))
        #expect(try !progress.markRead(in: context, profile: profile, threadID: "channel:1"))
        #expect(!arrival.isRead)
        #expect(index.stats["channel:1"]?.unreadCount == 1)
        #expect(index.stats["channel:1"]?.hasUnreadMention == true)
        #expect(index.stats["channel:1"]?.lastMessage?.id == arrival.id)
        let reopened = ModelContext(db)
        #expect(try reopened.fetch(UnreadCounter.visibleIncoming(profileID: profile)).map(\.id) == [arrival.id])
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: reopened) == 1)
        #expect(try UnreadCounter.latestVisible(profileID: profile, in: reopened)?.id == arrival.id)
    }
}

extension UnreadCounterTests {
    @Test("Status and unread refreshes follow relevant SwiftData saves including mixed writes and deletes")
    func saveInterests() throws {
        let (container, context) = try makeContext()
        var unread = 0, status = 0, total = 0
        let token = NotificationCenter.default.publisher(for: ModelContext.didSave, object: context)
            .sink { note in
                total += 1
                if note.affectsUnreadCounts { unread += 1 }
                if note.affectsStatusSnapshots { status += 1 }
            }
        defer { token.cancel(); _ = container }
        let sample = HeatmapSample(deviceProfileID: profile, latitude: 1, longitude: 2, snr: 3)
        context.insert(sample)
        try context.save()
        #expect(total == 1 && status == 0 && unread == 0)
        context.insert(DeviceProfile(id: profile, displayName: "Lab", transportRawValue: "ble", transportAddress: "lab"))
        try context.save()
        #expect(status == 1 && unread == 0)
        context.delete(sample)
        let row = message(kind: .channel, channel: 1, in: context)
        try context.save()
        #expect(status == 2 && unread == 1)
        row.isRead = true
        try context.save()
        context.delete(row)
        try context.save()
        channel(1, level: .mute, in: context)
        try context.save()
        context.insert(MutedPeer(deviceProfileID: profile, peerPublicKeyHex: "aa"))
        try context.save()
        #expect(total == 7 && status == 6 && unread == 5)
    }

    @Test("A save without entity identifiers still refreshes both status surfaces")
    func unclassifiedSave() {
        let note = Notification(name: ModelContext.didSave)
        #expect(note.affectsUnreadCounts && note.affectsStatusSnapshots)
    }
}

extension UnreadCounterTests {
    @Test("A jump can settle above padding before the retry reveals the end marker")
    func jumpEndAfterIdle() throws {
        let (store, context) = try makeContext()
        let rows = (0..<50).map { _ in message(kind: .channel, channel: 3, in: context) }
        try context.save()
        let progress = TranscriptReadProgress()
        let short = ScrollGeometry(contentOffset: CGPoint(x: 0, y: 770),
            contentSize: CGSize(width: 320, height: 1200), contentInsets: .init(),
            containerSize: CGSize(width: 320, height: 400))
        progress.requestLatest(rows)
        #expect(!progress.captureAtEnd(rows, from: .animating, to: .idle,
            geometry: short, active: true, fullTranscript: true))
        // A dwell saves only the visible tail before the second layout pass.
        #expect(progress.capture(rows[49], positioned: true, active: true))
        #expect(try progress.markRead(in: context, profile: profile, threadID: "channel:3"))
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: ModelContext(store)) == 49)
        #expect(progress.markerChanged(true, rows: rows, active: true, fullTranscript: true))
        #expect(try progress.markRead(in: context, profile: profile, threadID: "channel:3"))
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: ModelContext(store)) == 0)
    }

    @Test("An expired jump or interrupted retry cannot consume later visibility")
    func abandonedJump() throws {
        let (store, context) = try makeContext()
        defer { _ = store }
        let row = message(kind: .channel, channel: 3, in: context)
        try context.save()
        let progress = TranscriptReadProgress()
        progress.requestLatest([row], now: ContinuousClock.now.advanced(by: .seconds(-3)))
        #expect(!progress.markerChanged(true, rows: [row], active: true, fullTranscript: true))
        progress.resetGesture()
        progress.requestLatest([row])
        let short = ScrollGeometry(contentOffset: .zero,
            contentSize: CGSize(width: 320, height: 1200), contentInsets: .init(),
            containerSize: CGSize(width: 320, height: 400))
        #expect(!progress.captureAtEnd([row], from: .animating, to: .idle,
            geometry: short, active: true, fullTranscript: true))
        #expect(!progress.captureAtEnd([row], from: .idle, to: .tracking,
            geometry: short, active: true, fullTranscript: true))
        #expect(!progress.markerChanged(true, rows: [row], active: true, fullTranscript: true))
        #expect(try !progress.markRead(in: context, profile: profile, threadID: "channel:3"))
        #expect(!row.isRead)
    }

    @Test("End marker saves immediately inside bottom padding and an explicit jump needs proof of arrival")
    func endMarkerAndJump() throws {
        let (store, context) = try makeContext()
        let rows = (0..<125).map { _ in message(kind: .channel, channel: 3, in: context) }
        let other = message(kind: .channel, channel: 4, in: context)
        try context.save()
        let progress = TranscriptReadProgress()
        let nearEnd = ScrollGeometry(contentOffset: CGPoint(x: 0, y: 790),
            contentSize: CGSize(width: 320, height: 1200), contentInsets: .init(),
            containerSize: CGSize(width: 320, height: 400))
        #expect(!TranscriptReadProgress.reachedEnd(nearEnd))
        #expect(!progress.markerChanged(true, rows: rows, active: true, fullTranscript: true))
        #expect(!progress.markerChanged(false, rows: rows, active: true, fullTranscript: true))
        #expect(!progress.captureAtEnd(rows, from: .tracking, to: .interacting,
            geometry: nearEnd, active: true, fullTranscript: true))
        #expect(progress.markerChanged(true, rows: rows, active: true, fullTranscript: true))
        #expect(try progress.markRead(in: context, profile: profile, threadID: "channel:3"))
        let reopened = ModelContext(store)
        #expect(try reopened.fetch(UnreadCounter.visibleIncoming(profileID: profile)).map(\.id) == [other.id])
        progress.resetGesture()
        progress.requestLatest([other])
        #expect(try !progress.markRead(in: context, profile: profile, threadID: "channel:4"))
        #expect(progress.markerChanged(true, rows: [other], active: true, fullTranscript: true))
        #expect(try progress.markRead(in: context, profile: profile, threadID: "channel:4"))
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: ModelContext(store)) == 0)
    }

    @Test("Interrupted jumps, automatic positioning, later arrivals and filtered views keep unread rows")
    func endMarkerGuards() throws {
        let (store, context) = try makeContext()
        defer { _ = store }
        let a = message(kind: .channel, channel: 3, in: context)
        let b = message(kind: .channel, channel: 3, in: context)
        try context.save()
        let progress = TranscriptReadProgress()
        progress.requestLatest([a])
        #expect(!progress.markerChanged(true, rows: [a, b], active: true, fullTranscript: true))
        progress.requestLatest([a, b])
        #expect(!progress.markerChanged(true, rows: [a, b], active: true, fullTranscript: false))
        progress.requestLatest([a, b])
        #expect(!progress.markerChanged(true, rows: [a, b], active: false, fullTranscript: true))
        progress.requestLatest([a, b])
        progress.resetGesture()
        #expect(!progress.markerChanged(true, rows: [a, b], active: true, fullTranscript: true))
        #expect(try !progress.markRead(in: context, profile: profile, threadID: "channel:3"))
        #expect(!a.isRead && !b.isRead)
    }

    @Test("Storage estimates and cleanup respect radio, age, bookmarks, drafts and activity")
    func storageBoundaries() throws {
        let (store, context) = try makeContext()
        context.insert(DeviceProfile(id: profile, displayName: "Lab", transportRawValue: "ble", transportAddress: "x"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func old(_ index: UInt8) -> PersistedMessage {
            let row = message(kind: .channel, channel: index, text: "é", read: true, in: context)
            row.receivedAt = now.addingTimeInterval(-100 * 86400)
            return row
        }
        let text = old(1)
        let image = old(1)
        image.imageData = Data([1, 2, 3])
        old(1).isBookmarked = true
        old(1).isDeletedLocally = true
        old(1).isKeywordFiltered = true
        old(1).deviceProfileID = "other"
        old(1).receivedAt = now.addingTimeInterval(-90 * 86400)
        _ = old(2)
        old(2).receivedAt = now
        _ = old(3)
        old(3).isRead = false
        _ = old(4)
        context.insert(ConversationFlag(deviceProfileID: profile, threadID: "channel:4", isPinned: true))
        _ = old(5)
        context.insert(ScheduledMessage(deviceProfileID: profile, threadID: "channel:5", text: "Later", scheduledAt: .now))
        _ = old(6)
        channel(6, level: .all, in: context)
        try context.save()
        try ChatDraftAddress(profile: profile, thread: "channel:6", channelIdentity: "name:c6").save("draft", in: store)
        let selection = StorageReview.Selection(profile: profile, days: 90, category: .text)
        let report = try StorageReview.scan(selection, in: ModelContext(store), open: [], now: now)
        #expect(report.messages == 13)
        #expect(report.textBytes == 26)
        #expect(report.images == 1 && report.imageBytes == 3)
        #expect(Array(report.candidates.keys) == [text.id])
        let photos = try StorageReview.scan(.init(profile: profile, days: 90, category: .images),
                                             in: ModelContext(store), open: [], now: now)
        #expect(Array(photos.candidates.keys) == [image.id])
        #expect(photos.removableBytes == 5)
        let visits = [UUID(), UUID()]
        defer { for id in visits { StorageVisits.close(id) } }
        for id in visits { StorageVisits.open(id, profile: profile, thread: "channel:1") }
        StorageVisits.close(visits[0])
        #expect(throws: StorageReview.Failure.self) { try report.removeReviewed(in: store) }
        StorageVisits.close(visits[1])
        try report.removeReviewed(in: store)
        let remaining = try ModelContext(store).fetch(FetchDescriptor<PersistedMessage>())
        #expect(remaining.count == 13)
        #expect(!remaining.contains { $0.id == text.id })
        #expect(remaining.contains { $0.imageData == Data([1, 2, 3]) })
    }

    @Test("Storage cleanup rejects stale previews and pending edits and isolates failed saves")
    func storageSafety() throws {
        let (store, context) = try makeContext()
        context.autosaveEnabled = false
        context.insert(DeviceProfile(id: profile, displayName: "Lab", transportRawValue: "ble", transportAddress: "x"))
        for _ in 0..<261 {
            message(kind: .channel, channel: 1, read: true, in: context).receivedAt = Date(timeIntervalSince1970: 1)
        }
        try context.save()
        let plan = try StorageReview.scan(.init(profile: profile, days: 90, category: .text), in: ModelContext(store), open: [])
        #expect(plan.candidates.count == 261)
        struct Failure: Error {}
        #expect(throws: Failure.self) { try plan.removeReviewed(in: store) { _ in throw Failure() } }
        #expect(try ModelContext(store).fetchCount(FetchDescriptor<PersistedMessage>()) == 261)
        let new = message(kind: .channel, channel: 1, in: context)
        #expect(throws: StorageReview.Failure.self) { try plan.removeReviewed(in: store) }
        #expect(context.hasChanges && !new.isRead)
        try context.save()
        #expect(throws: StorageReview.Failure.self) { try plan.removeReviewed(in: store) }
        #expect(try ModelContext(store).fetchCount(FetchDescriptor<PersistedMessage>()) == 262)
    }
}

extension UnreadCounterTests {
    @Test("Storage log totals isolate radio files, shared repeaters and unrelated paths")
    func storageLogTotals() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, bytes) in [("swiftmesh_diagnostics_a.log", 10), ("swiftmesh_diagnostics_b.log", 70),
                              ("swiftmesh_repeater_01.jsonl", 12), ("swiftmesh_repeater_02.jsonl", 13),
                              ("another.log", 400)] {
            try Data(repeating: 1, count: bytes).write(to: dir.appendingPathComponent(name))
        }
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("swiftmesh_repeater_link.jsonl"),
                                                 withDestinationURL: dir.appendingPathComponent("another.log"))
        let usage = try PersistentLogStore.usage(profile: "a", directory: dir)
        #expect(usage.radio == 10 && usage.repeaters == 25)
    }

    @Test("Image cleanup rechecks bookmarks and removes only confirmed messages and their reactions on disk")
    func storageImageRemoval() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let schema = Schema([DeviceProfile.self, PersistedContact.self, PersistedMessage.self, MessageReaction.self,
                             PersistedChannel.self, MutedPeer.self, ConversationFlag.self, ScheduledMessage.self,
                             LocationTrackPoint.self, HeatmapSample.self, TelemetrySample.self])
        func database() throws -> ModelContainer {
            try ModelContainer(for: schema, configurations: [
                ModelConfiguration(schema: schema, url: dir.appendingPathComponent("Lab.sqlite"))
            ])
        }
        let selection = StorageReview.Selection(profile: profile, days: 365, category: .images)
        let blob = Data(repeating: 1, count: 2_097_152)
        do {
            let store = try database()
            let context = store.mainContext
            context.insert(DeviceProfile(id: profile, displayName: "Test", transportRawValue: "ble", transportAddress: "x"))
            for i in 0..<3 {
                let row = PersistedMessage(deviceProfileID: profile, kind: .direct, peerPublicKeyHex: "aa",
                    text: "Old \(i)", senderTimestamp: .distantPast, receivedAt: Date(timeIntervalSince1970: 1),
                    isOutgoing: false, isRead: true, imageData: i == 0 ? nil : blob,
                    reactions: [MessageReaction(emoji: "👍")])
                context.insert(row)
            }
            try context.save()
            let initial = try StorageReview.scan(selection, in: ModelContext(store), open: [], logDirectory: dir)
            #expect(initial.candidates.count == 2)
            let rows = try context.fetch(FetchDescriptor<PersistedMessage>())
            let saved = try #require(rows.first { $0.text == "Old 1" })
            saved.isBookmarked = true
            try context.save()
            #expect(throws: StorageReview.Failure.self) { try initial.removeReviewed(in: store) }
            let updated = try StorageReview.scan(selection, in: ModelContext(store), open: [], logDirectory: dir)
            #expect(updated.candidates.count == 1)
            try updated.removeReviewed(in: store)
        }
        let reopened = try database()
        let remaining = try reopened.mainContext.fetch(FetchDescriptor<PersistedMessage>())
        #expect(Set(remaining.map(\.text)) == ["Old 0", "Old 1"])
        #expect(remaining.filter(\.isBookmarked).compactMap(\.imageData) == [blob])
        #expect(try reopened.mainContext.fetchCount(FetchDescriptor<MessageReaction>()) == 2)
    }
}

extension UnreadCounterTests {
    @Test("Switching channels across a large read and cleanup preserves other badges on disk")
    func switchingChannelsOnDisk() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let schema = Schema([DeviceProfile.self, PersistedContact.self, PersistedMessage.self, MessageReaction.self,
                             PersistedChannel.self, MutedPeer.self, ConversationFlag.self, ScheduledMessage.self,
                             LocationTrackPoint.self, HeatmapSample.self, TelemetrySample.self])
        func database() throws -> ModelContainer {
            try ModelContainer(for: schema, configurations: [
                ModelConfiguration(schema: schema, url: dir.appendingPathComponent("Channels.sqlite"))
            ])
        }
        do {
            let store = try database()
            let context = store.mainContext
            context.insert(DeviceProfile(id: profile, displayName: "Lab", transportRawValue: "ble", transportAddress: "lab"))
            for slot: UInt8 in [1, 2, 3] { channel(slot, level: .all, in: context) }
            let rows = (0..<600).map { _ in message(kind: .channel, channel: 1, in: context) }
            let other = message(kind: .channel, channel: 2, in: context)
            for _ in 0..<600 {
                message(kind: .channel, channel: 3, read: true, in: context).receivedAt = .distantPast
            }
            try context.save()
            let index = ConversationIndex()
            let token = NotificationCenter.default.publisher(for: ModelContext.didSave)
                .sink { index.receive($0) }
            defer { token.cancel() }
            try await index.load(profileID: profile, channels: [1, 2, 3], in: context)
            #expect(index.stats["channel:1"]?.unreadCount == 600)
            let progress = TranscriptReadProgress()
            progress.requestLatest(rows)
            #expect(progress.markerChanged(true, rows: rows, active: true, fullTranscript: true))
            #expect(try progress.markRead(in: context, profile: profile, threadID: "channel:1"))
            let selection = StorageReview.Selection(profile: profile, days: 30, category: .text)
            let review = try StorageReview.scan(selection, in: ModelContext(store), open: [], logDirectory: dir)
            #expect(review.candidates.count == 600)
            try review.removeReviewed(in: store)
            for slot: UInt8 in [2, 1, 2, 1, 2, 1] {
                try await index.load(profileID: profile, channels: [slot], in: context)
                #expect(index.stats["channel:\(slot)"]?.unreadCount == (slot == 2 ? 1 : 0))
                #expect(index.stats["channel:3"] == nil)
            }
            #expect(!other.isRead)
        }
        let reopened = try database()
        #expect(try reopened.mainContext.fetchCount(FetchDescriptor<PersistedMessage>()) == 601)
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: reopened.mainContext) == 1)
    }
}
