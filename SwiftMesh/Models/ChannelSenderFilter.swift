//
//  ChannelSenderFilter.swift
//  SwiftMesh
//
//  Local presentation filters for the convention `Name: message` used by
//  some channel clients. A claimed label is not a cryptographic identity.
//

import Foundation
import SwiftData

@Model
public final class ChannelSenderFilter {
    @Attribute(.unique) public var id: String
    public var deviceProfileID: String
    public var channelIndex: UInt8
    public var displayName: String
    public var normalizedName: String
    public var createdAt: Date

    public init(deviceProfileID: String, channelIndex: UInt8, displayName: String, normalizedName: String) {
        self.id = "\(deviceProfileID):\(channelIndex):\(normalizedName)"
        self.deviceProfileID = deviceProfileID
        self.channelIndex = channelIndex
        self.displayName = displayName
        self.normalizedName = normalizedName
        self.createdAt = .now
    }
}

enum ClaimedChannelSender {
    static func parse(from text: String) -> (displayName: String, normalizedName: String)? {
        guard let parts = ChannelTextPrefix.split(text) else { return nil }
        let candidate = parts.sender
        let body = parts.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard candidate.count <= 48, !body.isEmpty else { return nil }

        let normalized = candidate
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !normalized.isEmpty else { return nil }
        return (String(candidate), normalized)
    }

    static func isHidden(
        text: String,
        deviceProfileID: String,
        channelIndex: UInt8,
        in context: ModelContext
    ) -> Bool {
        guard let sender = parse(from: text) else { return false }
        let profileID = deviceProfileID
        let normalizedName = sender.normalizedName
        let descriptor = FetchDescriptor<ChannelSenderFilter>(predicate: #Predicate {
            $0.deviceProfileID == profileID
                && $0.channelIndex == channelIndex
                && $0.normalizedName == normalizedName
        })
        return ((try? context.fetch(descriptor))?.isEmpty == false)
    }
}
