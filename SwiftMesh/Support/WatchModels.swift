//
//  WatchModels.swift
//  SwiftMesh
//
//  Compiled into both the SwiftMesh iOS app and the SwiftMeshWatch target
//  (see project.yml) — the wire format the two sides of WatchConnectivity
//  exchange. Neither target imports the other, so this is the one shared
//  vocabulary, matching how WidgetSnapshot.swift is shared with
//  SwiftMeshWidgets.
//
//  Scope: the Watch app only ever talks to whichever single device is
//  currently connected (SwiftMesh connects one radio at a time — see
//  DeviceHub's own doc comment), and only to direct-message and channel
//  threads. Room Server threads aren't reachable from the Watch in this
//  first pass — a Room's admin/session state doesn't have a foreground
//  send helper the way direct/channel messages do (see DeviceHub's
//  `sendForegroundDirectMessage`/`sendForegroundChannelMessage`), and
//  building one is a separate piece of work, not an oversight here.
//

import Foundation

public struct WatchChatSummary: Codable, Identifiable, Sendable, Hashable {
    /// Opaque identifier the phone hands out and later parses back apart —
    /// the Watch never needs to understand its structure, only round-trip
    /// it in a fetch/send request.
    public let threadKey: String
    public var id: String { threadKey }
    public let title: String
    public let lastMessagePreview: String?
    public let unreadCount: Int
    public let updatedAt: Date
    /// Channels only: "all", "mentions" or "mute" (ConversationNotificationLevel's
    /// raw values). Optional so an older phone build still decodes.
    public let notificationLevel: String?
    /// Whether any unread message in the thread mentions this node.
    public let hasUnreadMention: Bool?
    public let isChannel: Bool?

    public init(
        threadKey: String,
        title: String,
        lastMessagePreview: String?,
        unreadCount: Int,
        updatedAt: Date,
        notificationLevel: String? = nil,
        hasUnreadMention: Bool? = nil,
        isChannel: Bool? = nil
    ) {
        self.threadKey = threadKey
        self.title = title
        self.lastMessagePreview = lastMessagePreview
        self.unreadCount = unreadCount
        self.updatedAt = updatedAt
        self.notificationLevel = notificationLevel
        self.hasUnreadMention = hasUnreadMention
        self.isChannel = isChannel
    }

    public var isMuted: Bool { notificationLevel == "mute" }
    public var isMentionsOnly: Bool { notificationLevel == "mentions" }
    /// Grey badge, as on the phone: muted or mentions-only with no mention.
    public var hasQuietBadge: Bool { (isMuted || isMentionsOnly) && hasUnreadMention != true }
}

/// Where an outgoing message has got to, as the watch shows it.
public enum WatchDeliveryState: String, Codable, Sendable {
    /// Watch-only: waiting for the phone to come back in range.
    case queued
    case sending
    case sent
    /// A channel message that a repeater was heard re-broadcasting.
    case heard
    case delivered
    case failed
}

public struct WatchMessage: Codable, Identifiable, Sendable, Hashable {
    public let id: String
    public let text: String
    public let isOutgoing: Bool
    public let timestamp: Date
    /// Channel messages: who sent it (the text then holds only the body).
    public let senderName: String?
    public let delivery: WatchDeliveryState?
    public let hopCount: Int?

    public init(
        id: String,
        text: String,
        isOutgoing: Bool,
        timestamp: Date,
        senderName: String? = nil,
        delivery: WatchDeliveryState? = nil,
        hopCount: Int? = nil
    ) {
        self.id = id
        self.text = text
        self.isOutgoing = isOutgoing
        self.timestamp = timestamp
        self.senderName = senderName
        self.delivery = delivery
        self.hopCount = hopCount
    }
}

/// A mesh node for the watch's node list and compass.
public struct WatchNode: Codable, Identifiable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable {
        case chat, repeater, room, sensor
    }

    public let publicKeyHex: String
    public var id: String { publicKeyHex }
    public let name: String
    public let kind: Kind
    /// Nil when the node hasn't advertised a position.
    public let latitude: Double?
    public let longitude: Double?
    public let lastHeard: Date
    public let isFavorite: Bool
    /// Set for chat contacts, so the watch can open the conversation.
    public let threadKey: String?

    public init(publicKeyHex: String, name: String, kind: Kind, latitude: Double?, longitude: Double?,
                lastHeard: Date, isFavorite: Bool, threadKey: String?) {
        self.publicKeyHex = publicKeyHex
        self.name = name
        self.kind = kind
        self.latitude = latitude
        self.longitude = longitude
        self.lastHeard = lastHeard
        self.isFavorite = isFavorite
        self.threadKey = threadKey
    }

    public var hasPosition: Bool { latitude != nil && longitude != nil }
}

/// The reply to a node-list request: the nodes plus the radio's own
/// advertised position, which the watch uses for distances when it has no
/// GPS fix of its own.
public struct WatchNodeList: Codable, Sendable {
    public let nodes: [WatchNode]
    public let ownLatitude: Double?
    public let ownLongitude: Double?

    public init(nodes: [WatchNode], ownLatitude: Double?, ownLongitude: Double?) {
        self.nodes = nodes
        self.ownLatitude = ownLatitude
        self.ownLongitude = ownLongitude
    }
}

/// Compass helpers shared by the watch compass and its tests.
public enum WatchCompass {
    /// How close (degrees either side) counts as facing the target.
    public static let onTargetTolerance = 10.0

    /// Where the target is relative to where you're facing, in degrees
    /// from -180 (behind, to the left) to 180.
    public static func relativeBearing(target: Double, heading: Double) -> Double {
        var delta = (target - heading).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        return delta
    }

    public static func isOnTarget(target: Double, heading: Double) -> Bool {
        abs(relativeBearing(target: target, heading: heading)) <= onTargetTolerance
    }

    /// The text a "share my location" message sends.
    public static func locationMessage(latitude: Double, longitude: Double) -> String {
        String(format: "My location: %.5f, %.5f", latitude, longitude)
    }
}

/// Application-context key for the phone's canned messages, shown on the
/// watch as one-tap quick replies.
public let watchApplicationContextCannedKey = "canned"

/// One-tap replies for a thread: a few suggestions that fit the last
/// incoming message, then the user's own canned messages.
public enum WatchQuickReplies {
    public static let maxCount = 6

    public static func suggestions(lastIncoming: String?, canned: [String]) -> [String] {
        var replies = contextual(for: lastIncoming)
        for message in canned where !replies.contains(where: { $0.caseInsensitiveCompare(message) == .orderedSame }) {
            replies.append(message)
        }
        return Array(replies.prefix(maxCount))
    }

    static func contextual(for text: String?) -> [String] {
        guard let text else { return [] }
        let lowered = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lowered.isEmpty else { return [] }
        let words = Set(lowered.split(whereSeparator: { !$0.isLetter && $0 != "'" }).map(String.init))
        if lowered.contains("where are you") || lowered.contains("where r u") || words.contains("eta") {
            return ["On my way", "Almost there", "Here"]
        }
        if lowered.contains("you ok") || lowered.contains("are you okay") || lowered.contains("all good") {
            return ["I'm OK", "Need help"]
        }
        if lowered.hasSuffix("?") {
            return ["Yes", "No", "Not sure"]
        }
        if words.contains("thanks") || words.contains("thank") || words.contains("thx") {
            return ["You're welcome"]
        }
        return []
    }
}

/// Application-context payload key the phone pushes chat summaries under.
public let watchApplicationContextChatsKey = "chats"

/// A glanceable status summary for the Watch complication — connection
/// state lives only on the phone (the Watch has no BLE/serial session of
/// its own), so this is pushed alongside `WatchChatSummary` rather than
/// derived on-watch. `WatchConnectivityClient` persists the latest one to
/// an App-Group file (`WatchStatusSnapshotStore`) so the complication's own
/// process — a separate WidgetKit extension — can read it without needing
/// a live WatchConnectivity session of its own.
public struct WatchStatusSummary: Codable, Sendable, Hashable {
    public let isConnected: Bool
    public let deviceDisplayName: String?
    public let totalUnreadCount: Int
    public let updatedAt: Date

    /// The phone re-sends status at least every 45 minutes while running
    /// (WatchConnectivityService.heartbeatInterval), so anything older than
    /// this means the phone app stopped updating.
    public static let staleAfter: TimeInterval = 2 * 60 * 60

    public func isStale(at date: Date = .now) -> Bool {
        date.timeIntervalSince(updatedAt) > Self.staleAfter
    }

    // Radio details for the watch's status screen and complications. All
    // optional: an older phone build doesn't send them, and a node that
    // hasn't reported a value yet leaves it nil.
    public let batteryMillivolts: Int?
    public let rssi: Int?
    public let snr: Double?
    public let nodesHeardLastHour: Int?
    public let contactCount: Int?
    public let repeaterCount: Int?
    public let lastSender: String?
    public let lastMessageAt: Date?

    public init(
        isConnected: Bool,
        deviceDisplayName: String?,
        totalUnreadCount: Int,
        updatedAt: Date,
        batteryMillivolts: Int? = nil,
        rssi: Int? = nil,
        snr: Double? = nil,
        nodesHeardLastHour: Int? = nil,
        contactCount: Int? = nil,
        repeaterCount: Int? = nil,
        lastSender: String? = nil,
        lastMessageAt: Date? = nil
    ) {
        self.isConnected = isConnected
        self.deviceDisplayName = deviceDisplayName
        self.totalUnreadCount = totalUnreadCount
        self.updatedAt = updatedAt
        self.batteryMillivolts = batteryMillivolts
        self.rssi = rssi
        self.snr = snr
        self.nodesHeardLastHour = nodesHeardLastHour
        self.contactCount = contactCount
        self.repeaterCount = repeaterCount
        self.lastSender = lastSender
        self.lastMessageAt = lastMessageAt
    }

    /// Rough charge from the node's voltage (single-cell LiPo, 3.3 V empty,
    /// 4.2 V full). Duplicates BatteryEstimate, which the watch targets
    /// don't compile in.
    public var batteryPercent: Int? {
        batteryMillivolts.map { Int((min(max((Double($0) - 3300) / 900, 0), 1) * 100).rounded()) }
    }

    /// The fields the complications draw. A change in anything else (signal
    /// readings, say) mustn't cost a WidgetKit reload.
    public func complicationDiffers(from other: WatchStatusSummary?) -> Bool {
        guard let other else { return true }
        return isConnected != other.isConnected
            || deviceDisplayName != other.deviceDisplayName
            || totalUnreadCount != other.totalUnreadCount
            || batteryPercent.map { $0 / 5 } != other.batteryPercent.map { $0 / 5 }
            || lastSender != other.lastSender
    }
}

/// Application-context payload key the phone pushes the status summary under.
public let watchApplicationContextStatusKey = "status"

/// `session(_:didReceiveMessage:replyHandler:)` request/reply shapes, kept
/// as plain dictionaries (WatchConnectivity's own API shape) rather than a
/// Codable envelope — both sides already need to branch on "type" before
/// they know which payload fields apply, so a manual dictionary reads no
/// worse than a decoded enum would here.
public enum WatchRequestKey {
    public static let type = "type"
    public static let threadKey = "threadKey"
    public static let text = "text"
    public static let messages = "messages"
    public static let sent = "sent"
    public static let messageID = "messageID"
    public static let ok = "ok"
    public static let nodes = "nodes"
}

public enum WatchRequestType {
    public static let fetchMessages = "fetchMessages"
    public static let sendMessage = "sendMessage"
    public static let markRead = "markRead"
    public static let retry = "retry"
    public static let fetchNodes = "fetchNodes"
}
