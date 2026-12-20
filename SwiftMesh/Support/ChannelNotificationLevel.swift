//
//  ChannelNotificationLevel.swift
//  SwiftMesh
//
//  One place to read and change a channel's notification level, so the chat
//  screen, the Chats list and Manage Channels all agree. MessagingCenter
//  honours the level (All / Mentions Only / Mute) when a message arrives.
//

import Foundation

extension PersistedChannel {
    /// All, Mentions Only (notify only when a message mentions this node's
    /// name), or Mute. `isMuted` predates levels and is kept in step.
    var notificationLevel: ConversationNotificationLevel {
        get {
            ConversationNotificationLevel(rawValue: notificationLevelRawValue) ?? (isMuted ? .mute : .all)
        }
        set {
            notificationLevelRawValue = newValue.rawValue
            isMuted = newValue == .mute
        }
    }
}

extension ConversationNotificationLevel {
    var systemImage: String {
        switch self {
        case .all: "bell"
        case .mentions: "at"
        case .mute: "bell.slash"
        }
    }

    /// Filled symbol for the small indicator on a Chats list row.
    var rowSymbol: String {
        switch self {
        case .all: "bell.fill"
        case .mentions: "at"
        case .mute: "bell.slash.fill"
        }
    }

    var rowLabel: String {
        switch self {
        case .all: String(localized: "Notifies for all messages")
        case .mentions: String(localized: "Notifies only for mentions")
        case .mute: String(localized: "Muted channel")
        }
    }

    /// Toast shown after changing a conversation's level.
    func confirmation(for name: String) -> String {
        switch self {
        case .all: String(localized: "\(name): all messages notify")
        case .mentions: String(localized: "\(name): only mentions notify")
        case .mute: String(localized: "\(name) muted")
        }
    }
}
