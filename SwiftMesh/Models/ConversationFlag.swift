//
//  ConversationFlag.swift
//  SwiftMesh
//
//  Pin/archive state for a conversation (channel, DM, or Room), keyed by the
//  same `threadID` ChatsListView already uses to group messages — so one
//  table covers all three target types instead of splitting pin state
//  across PersistedChannel (channels) and MutedPeer (direct/room) the way
//  mute preferences already do. Lazily created only once a conversation is
//  actually pinned or archived, same pattern as MutedPeer.
//

import Foundation
import SwiftData

@Model
public final class ConversationFlag {
    @Attribute(.unique) public var id: String  // "<deviceProfileID>:<threadID>"
    public var deviceProfileID: String
    public var threadID: String
    public var isPinned: Bool
    public var isArchived: Bool
    /// Backs pinned-conversation sort order (most recently pinned first),
    /// separate from `isPinned` itself so un-pinning then re-pinning moves a
    /// conversation back to the top rather than leaving it stuck wherever it
    /// first was.
    public var pinnedAt: Date?

    public init(
        deviceProfileID: String, threadID: String,
        isPinned: Bool = false, isArchived: Bool = false, pinnedAt: Date? = nil
    ) {
        self.id = "\(deviceProfileID):\(threadID)"
        self.deviceProfileID = deviceProfileID
        self.threadID = threadID
        self.isPinned = isPinned
        self.isArchived = isArchived
        self.pinnedAt = pinnedAt
    }
}
