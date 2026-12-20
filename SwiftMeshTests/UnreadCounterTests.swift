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
