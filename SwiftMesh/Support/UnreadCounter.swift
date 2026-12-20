//
//  UnreadCounter.swift
//  SwiftMesh
//
//  The unread total shown on the app icon, the connection strip and the
//  widgets. It counts only messages that would have alerted under the
//  conversation's notification setting (the same rule NotificationGate
//  applies when a message arrives): everything on an "All Messages"
//  thread, only mentions of this node on a "Mentions Only" one, nothing
//  on a muted one. A direct message is addressed to this node, so it
//  counts unless its sender is muted. A real MAYDAY/URGENT always counts.
//  Each chat's own row still shows every unread message it holds.
//

import Foundation
import SwiftData

enum UnreadCounter {
    /// Unread, incoming, not locally deleted messages for `profileID` that
    /// the conversation's notification level lets through.
    @MainActor
    static func alertingUnreadCount(profileID: String, modelContext: ModelContext) -> Int {
        let unread = (try? modelContext.fetch(FetchDescriptor<PersistedMessage>(
            predicate: #Predicate<PersistedMessage> {
                $0.deviceProfileID == profileID && $0.isRead == false && $0.isOutgoing == false && $0.isDeletedLocally == false
            }
        ))) ?? []
        guard !unread.isEmpty else { return 0 }

        let channels = (try? modelContext.fetch(FetchDescriptor<PersistedChannel>(
            predicate: #Predicate<PersistedChannel> { $0.deviceProfileID == profileID }
        ))) ?? []
        let channelLevels = Dictionary(channels.map { ($0.index, level(of: $0)) }, uniquingKeysWith: { a, _ in a })

        let peers = (try? modelContext.fetch(FetchDescriptor<MutedPeer>(
            predicate: #Predicate<MutedPeer> { $0.deviceProfileID == profileID }
        ))) ?? []
        let peerLevels = Dictionary(peers.map { ($0.peerPublicKeyHex, level(of: $0)) }, uniquingKeysWith: { a, _ in a })

        return unread.filter { message in
            counts(message, channelLevels: channelLevels, peerLevels: peerLevels)
        }.count
    }

    static func counts(
        _ message: PersistedMessage,
        channelLevels: [UInt8: ConversationNotificationLevel],
        peerLevels: [String: ConversationNotificationLevel]
    ) -> Bool {
        let level: ConversationNotificationLevel
        let mentioned: Bool
        switch message.kind {
        case .channel:
            level = message.channelIndex.flatMap { channelLevels[$0] } ?? .all
            mentioned = message.isMention
        case .room:
            level = message.peerPublicKeyHex.flatMap { peerLevels[$0] } ?? .all
            mentioned = message.isMention
        case .direct:
            level = message.peerPublicKeyHex.flatMap { peerLevels[$0] } ?? .all
            mentioned = true
        }
        let report = MECPReport.parse(messageText: message.text, isChannel: message.kind == .channel)
        return NotificationGate.shouldNotify(level: level, mentioned: mentioned, report: report)
    }

    private static func level(of channel: PersistedChannel) -> ConversationNotificationLevel {
        ConversationNotificationLevel(rawValue: channel.notificationLevelRawValue) ?? (channel.isMuted ? .mute : .all)
    }

    private static func level(of peer: MutedPeer) -> ConversationNotificationLevel {
        ConversationNotificationLevel(rawValue: peer.notificationLevelRawValue) ?? .mute
    }
}
