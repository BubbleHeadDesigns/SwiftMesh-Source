//
//  MutePreferences.swift
//  SwiftMesh
//
//  Direct-message mute state (channel mute lives on PersistedChannel since a
//  channel is already a persisted row; a DM peer might not be a saved
//  contact yet, so it gets its own small table).
//

import Foundation
import SwiftData

enum ConversationNotificationLevel: String, CaseIterable, Identifiable {
    case all
    case mentions
    case mute

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "All Messages")
        case .mentions: String(localized: "Mentions Only")
        case .mute: String(localized: "Mute")
        }
    }
}

@Model
public final class MutedPeer {
    @Attribute(.unique) public var id: String  // "<deviceProfileID>:<peerPublicKeyHex>"
    public var deviceProfileID: String
    public var peerPublicKeyHex: String
    public var mutedAt: Date
    /// Existing rows predate notification levels and represented a mute, so
    /// the default preserves that behavior during lightweight migration.
    public var notificationLevelRawValue: String = ConversationNotificationLevel.mute.rawValue

    public init(deviceProfileID: String, peerPublicKeyHex: String, mutedAt: Date = .now) {
        self.id = "\(deviceProfileID):\(peerPublicKeyHex)"
        self.deviceProfileID = deviceProfileID
        self.peerPublicKeyHex = peerPublicKeyHex
        self.mutedAt = mutedAt
        self.notificationLevelRawValue = ConversationNotificationLevel.mute.rawValue
    }
}
