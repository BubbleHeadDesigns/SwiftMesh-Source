//
//  PersistedChannel.swift
//  SwiftMesh
//

import Foundation
import SwiftData

@Model
public final class PersistedChannel {
    @Attribute(.unique) public var id: String  // "<deviceProfileID>:<index>"
    public var deviceProfileID: String
    public var index: UInt8
    public var name: String
    public var secretHex: String
    public var isMuted: Bool
    /// Retains `isMuted` for migration compatibility while adding MeshCore
    /// One-style All / Mentions / Mute notifications.
    public var notificationLevelRawValue: String = ConversationNotificationLevel.all.rawValue
    public var createdAt: Date

    public init(
        deviceProfileID: String,
        index: UInt8,
        name: String,
        secretHex: String,
        isMuted: Bool = false,
        createdAt: Date = .now
    ) {
        self.id = "\(deviceProfileID):\(index)"
        self.deviceProfileID = deviceProfileID
        self.index = index
        self.name = name
        self.secretHex = secretHex
        self.isMuted = isMuted
        self.notificationLevelRawValue = isMuted
            ? ConversationNotificationLevel.mute.rawValue
            : ConversationNotificationLevel.all.rawValue
        self.createdAt = createdAt
    }
}
