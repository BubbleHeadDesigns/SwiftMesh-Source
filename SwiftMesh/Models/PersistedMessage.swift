//
//  PersistedMessage.swift
//  SwiftMesh
//
//  The device does not retain message history (`getMessage()` drains a
//  transient queue), so SwiftMesh's local copy is the only durable record.
//  One model covers direct messages, channel messages, and this app's own
//  channel-datagram-based image transfers (see ImageTransferService).
//

import Foundation
import SwiftData

public enum MessageKind: String, Codable, Sendable {
    case direct
    case room
    case channel
}

public enum DeliveryStatus: String, Codable, Sendable {
    case sending
    case sent        // queued by the device; awaiting ack
    case acknowledged
    case failed
    /// Not applicable — channel broadcasts have no per-recipient ack.
    case notApplicable
}

@Model
public final class MessageReaction {
    public var emoji: String
    public var addedAt: Date
    /// Local-only (see docs/PLAN.md open question #1: no verified interop
    /// format for reactions across MeshCore clients), so this never leaves
    /// the device that added it.
    public init(emoji: String, addedAt: Date = .now) {
        self.emoji = emoji
        self.addedAt = addedAt
    }
}

@Model
public final class PersistedMessage {
    // The per-message lookups (channel echo check, room dedupe, newest
    // message, unread count) each filtered the whole table before.
    #Index<PersistedMessage>(
        [\.deviceProfileID, \.channelIndex, \.senderTimestamp],
        [\.deviceProfileID, \.peerPublicKeyHex, \.senderTimestamp],
        [\.deviceProfileID, \.receivedAt],
        [\.deviceProfileID, \.isRead, \.isOutgoing, \.isDeletedLocally]
    )
    @Attribute(.unique) public var id: UUID
    public var deviceProfileID: String
    public var kindRawValue: String

    // Direct messages
    public var peerPublicKeyHex: String?

    // Channel messages
    public var channelIndex: UInt8?
    /// Sender key prefix from the correlated raw packet. Channel messages do
    /// not expose a full sender key, but this allows an ACK to address a
    /// known sender by name or compact ID without inventing an identity.
    public var senderPublicKeyPrefixHex: String?

    /// The four-byte identity prefix the Room Server reported for the post's
    /// author. It is a display hint, not a verified full public key.
    public var roomAuthorPrefixHex: String?

    public var text: String
    public var textTypeRawValue: UInt8
    public var senderTimestamp: Date
    public var receivedAt: Date
    public var isOutgoing: Bool
    public var deliveryStatusRawValue: String
    public var expectedAckHex: String?
    public var snr: Double?
    /// RSSI from the RX-log record correlated to this received message.
    /// The decoded message event itself supplies SNR but not RSSI.
    public var rssi: Int?
    public var pathLength: UInt8?
    /// The actual per-hop hashes this specific packet crossed to reach us
    /// (comma-separated hex, outermost hop first) — correlated from the RX
    /// log stream at receive time (see MessagingCenter.correlatePath),
    /// since the decoded message event itself only carries pathLength, a
    /// count. nil for outgoing messages, or when no matching RX log entry
    /// was found in time (e.g. Diagnostics wasn't attached yet).
    public var pathHopsHex: String?
    /// How many additional times this device heard the identical packet
    /// relayed by another node — grouped by RX log's packetHash, which
    /// stays stable across every hop's retransmission of the same logical
    /// packet (see PersistedRxLogEntry.packetHash). 0 means "no repeats
    /// heard, or nothing was correlated at all" — those two cases aren't
    /// distinguished, same as pathHopsHex being nil either way already.
    /// Never set for outgoing messages: this device never sees an RX log
    /// entry for its own initial transmission, only for repeats OF it,
    /// which needs separate tracking this doesn't attempt yet.
    public var heardRepeats: Int = 0
    /// Known repeater names resolved from the paths of echoed copies of an
    /// outgoing channel message. Stored as newline-separated display names
    /// so it remains lightweight and survives app relaunches/backups.
    public var observedRepeaterNamesStorage: String = ""
    /// Full public keys for repeaters identified from observed echo paths.
    /// Keeping the full key lets the UI render a user-selected 1-4 byte ID
    /// without losing identity when the display preference changes.
    public var observedRepeaterPublicKeysStorage: String = ""
    public var retryCount: Int

    public var isRead: Bool
    public var isDeletedLocally: Bool
    /// Local-only bookmark for preserving a message without changing its
    /// mesh delivery, content, or visibility to other clients.
    public var isBookmarked: Bool = false
    /// Whether this message's text matched the connected node's own name
    /// (see MessagingCenter.textMentions) at receive time — computed once
    /// and stored, rather than only existing transiently for the push
    /// notification, so the chat list and message bubbles can still show a
    /// mention indicator after the notification itself is gone or was
    /// never seen (e.g. the app was foregrounded in a different
    /// conversation when it arrived). Only ever set for channel and room
    /// messages — a direct message has no mention concept, every DM is
    /// already addressed to you.
    public var isMention: Bool = false
    /// Matched a Settings › Keyword Filters entry when it arrived (see
    /// KeywordFilter). Stored read and silent; chats hide it unless
    /// "Show Filtered" is on.
    public var isKeywordFiltered: Bool = false

    // Attachments (this app's own dataType-namespaced channel datagram
    // scheme; see ImageTransferService — not interoperable with other
    // MeshCore clients' image formats).
    @Attribute(.externalStorage) public var imageData: Data?
    public var imageTransferID: UUID?

    // Link preview (fetched locally from a URL found in the text; never
    // sent over the mesh).
    public var linkPreviewTitle: String?
    public var linkPreviewURL: String?
    public var linkPreviewImageURL: String?

    @Relationship(deleteRule: .cascade) public var reactions: [MessageReaction]

    public init(
        id: UUID = UUID(),
        deviceProfileID: String,
        kind: MessageKind,
        peerPublicKeyHex: String? = nil,
        channelIndex: UInt8? = nil,
        senderPublicKeyPrefixHex: String? = nil,
        roomAuthorPrefixHex: String? = nil,
        text: String,
        textTypeRawValue: UInt8 = 0,
        senderTimestamp: Date,
        receivedAt: Date = .now,
        isOutgoing: Bool,
        deliveryStatus: DeliveryStatus = .notApplicable,
        expectedAckHex: String? = nil,
        snr: Double? = nil,
        rssi: Int? = nil,
        pathLength: UInt8? = nil,
        pathHopsHex: String? = nil,
        heardRepeats: Int = 0,
        observedRepeaterNames: [String] = [],
        retryCount: Int = 0,
        isRead: Bool = false,
        isDeletedLocally: Bool = false,
        isBookmarked: Bool = false,
        isMention: Bool = false,
        imageData: Data? = nil,
        imageTransferID: UUID? = nil,
        reactions: [MessageReaction] = []
    ) {
        self.id = id
        self.deviceProfileID = deviceProfileID
        self.kindRawValue = kind.rawValue
        self.peerPublicKeyHex = peerPublicKeyHex
        self.channelIndex = channelIndex
        self.senderPublicKeyPrefixHex = senderPublicKeyPrefixHex
        self.roomAuthorPrefixHex = roomAuthorPrefixHex
        self.text = text
        self.textTypeRawValue = textTypeRawValue
        self.senderTimestamp = senderTimestamp
        self.receivedAt = receivedAt
        self.isOutgoing = isOutgoing
        self.deliveryStatusRawValue = deliveryStatus.rawValue
        self.expectedAckHex = expectedAckHex
        self.snr = snr
        self.rssi = rssi
        self.pathLength = pathLength
        self.pathHopsHex = pathHopsHex
        self.heardRepeats = heardRepeats
        self.observedRepeaterNamesStorage = observedRepeaterNames.joined(separator: "\n")
        self.retryCount = retryCount
        self.isRead = isRead
        self.isDeletedLocally = isDeletedLocally
        self.isBookmarked = isBookmarked
        self.isMention = isMention
        self.imageData = imageData
        self.imageTransferID = imageTransferID
        self.reactions = reactions
    }

    public var kind: MessageKind { MessageKind(rawValue: kindRawValue) ?? .direct }
    public var deliveryStatus: DeliveryStatus {
        get { DeliveryStatus(rawValue: deliveryStatusRawValue) ?? .notApplicable }
        set { deliveryStatusRawValue = newValue.rawValue }
    }

    public var observedRepeaterNames: [String] {
        observedRepeaterNamesStorage.split(separator: "\n").map(String.init)
    }

    public var observedRepeaterPublicKeys: [String] {
        observedRepeaterPublicKeysStorage.split(separator: "\n").map(String.init)
    }

    /// A conversation identity: one thread per peer (direct) or per channel.
    public var threadID: String {
        switch kind {
        case .direct: "direct:\(peerPublicKeyHex ?? "unknown")"
        case .room: "room:\(peerPublicKeyHex ?? "unknown")"
        case .channel: "channel:\(channelIndex.map(String.init) ?? "?")"
        }
    }
}
