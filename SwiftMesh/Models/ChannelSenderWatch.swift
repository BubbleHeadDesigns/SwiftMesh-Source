//
//  ChannelSenderWatch.swift
//  SwiftMesh
//
//  Forces a notification whenever any channel message claims a watched
//  `Name: message` label — on ANY channel for the device, not scoped to
//  one like ChannelSenderFilter (hiding) is. A person posting under one
//  name is expected to do so consistently across channels, so unlike
//  hiding (where scoping per-channel limits false hides), an alert is
//  opt-in and low-cost to apply globally. Fires even if the channel
//  itself is muted or set to Mentions Only. Same identity caveat as
//  ChannelSenderFilter: a claimed label is presentation text, not
//  authenticated identity.
//

import Foundation
import SwiftData

@Model
public final class ChannelSenderWatch {
    @Attribute(.unique) public var id: String
    public var deviceProfileID: String
    public var displayName: String
    public var normalizedName: String
    public var createdAt: Date

    public init(deviceProfileID: String, displayName: String, normalizedName: String) {
        self.id = "\(deviceProfileID):\(normalizedName)"
        self.deviceProfileID = deviceProfileID
        self.displayName = displayName
        self.normalizedName = normalizedName
        self.createdAt = .now
    }
}

extension ClaimedChannelSender {
    static func isWatched(
        text: String,
        deviceProfileID: String,
        in context: ModelContext
    ) -> Bool {
        guard let sender = parse(from: text) else { return false }
        let profileID = deviceProfileID
        let normalizedName = sender.normalizedName
        let descriptor = FetchDescriptor<ChannelSenderWatch>(predicate: #Predicate {
            $0.deviceProfileID == profileID && $0.normalizedName == normalizedName
        })
        return ((try? context.fetch(descriptor))?.isEmpty == false)
    }
}
