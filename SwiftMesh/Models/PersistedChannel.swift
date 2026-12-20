//
//  PersistedChannel.swift
//  SwiftMesh
//

import Foundation
import CryptoKit
import MeshCore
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

/// A slot number is an address, not evidence of the original audience.
/// Bind the key digest to the radio and slot. Never infer a legacy row's
/// original key from the current channel table.
enum ChannelDestination {
    static func fingerprint(profile: String, index: UInt8, secret: Data) -> Data? {
        guard secret.count == 16, secret.contains(where: { $0 != 0 }) else { return nil }
        var input = Data(profile.utf8)
        input.append(index)
        input.append(secret)
        return Data(SHA256.hash(data: input))
    }

    @MainActor
    static func current(in context: ModelContext, profile: String, index: UInt8) -> Data? {
        let request = FetchDescriptor<PersistedChannel>(predicate: #Predicate {
            $0.deviceProfileID == profile && $0.index == index
        })
        guard let rows = try? context.fetch(request), rows.count == 1,
              let channel = rows.first, !channel.isDeleted, channel.secretHex.utf8.count == 32,
              let secret = Data(hexString: channel.secretHex) else { return nil }
        return fingerprint(profile: profile, index: index, secret: secret)
    }

    @MainActor
    static func verify(_ expected: Data?, in context: ModelContext, profile: String, index: UInt8,
                       read: (UInt8) async throws -> ChannelInfo) async -> Bool {
        guard let expected, current(in: context, profile: profile, index: index) == expected,
              let live = try? await read(index), !Task.isCancelled, live.index == index,
              fingerprint(profile: profile, index: index, secret: live.secret) == expected else { return false }
        return current(in: context, profile: profile, index: index) == expected
    }
}
