//
//  ScheduledMessage.swift
//  SwiftMesh
//
//  A composed message queued to send at a future time (Chat Composer >
//  Schedule Send). Stored on this device only; sending happens later, from
//  MessagingCenter's own scheduled-send check (see its attach()), only
//  while the app is running and the target device is connected — there is
//  no server or background-execution mechanism to fire it otherwise.
//  `threadID` reuses ChatThread's own "channel:<index>" / "direct:<hex>" /
//  "room:<hex>" format so the firing check can resolve the right send call
//  without a second, parallel target representation.
//

import Foundation
import SwiftData

@Model
public final class ScheduledMessage {
    @Attribute(.unique) public var id: UUID
    public var deviceProfileID: String
    public var threadID: String
    public var text: String
    public var scheduledAt: Date
    public var createdAt: Date

    public init(
        id: UUID = UUID(), deviceProfileID: String, threadID: String,
        text: String, scheduledAt: Date, createdAt: Date = .now
    ) {
        self.id = id
        self.deviceProfileID = deviceProfileID
        self.threadID = threadID
        self.text = text
        self.scheduledAt = scheduledAt
        self.createdAt = createdAt
    }
}
