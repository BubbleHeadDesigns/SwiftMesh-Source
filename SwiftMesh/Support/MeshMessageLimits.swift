//
//  MeshMessageLimits.swift
//  SwiftMesh
//
//  The maximum text a single message can carry over the mesh. Not exposed
//  anywhere in the vendored companion-protocol package — that package only
//  talks to the companion device over BLE/USB/WiFi, and the companion
//  firmware itself re-encodes each message into the actual over-the-air
//  LoRa packet, which is where this cap really applies.
//
//  `maxTextBytes` is the firmware's own `MAX_TEXT_LEN` constant, confirmed
//  directly against the public MeshCore firmware source
//  (github.com/meshcore-dev/MeshCore, src/helpers/BaseChatMesh.h):
//
//      #define MAX_TEXT_LEN (10*CIPHER_BLOCK_SIZE)
//      // must be LESS than (MAX_PACKET_PAYLOAD - 4 - CIPHER_MAC_SIZE - 1)
//
//  CIPHER_BLOCK_SIZE is the AES block size (16 bytes), so this is 160 bytes
//  — a value the firmware's own comment confirms is deliberately smaller
//  than the ~171-184 byte ceiling the raw packet envelope alone would
//  allow (MeshCore's own GitHub issue #2583 explicitly discusses this gap:
//  "could actually be raised to 11 blocks = 172 bytes" but isn't, today).
//  A previous version of this file derived the cap purely from packet-
//  envelope math (184-byte MAX_PACKET_PAYLOAD minus crypto/header
//  overhead) without knowing the firmware enforces this separate, smaller
//  constant first — which let the app's own check pass messages the real
//  firmware then rejected. Confirmed live: user reported sends failing
//  well under the old, too-generous 171-byte warning threshold.
//
//  Channel (group) messages have a SECOND, separate reduction that's
//  specific to them: MeshCore firmware prepends the sending node's own
//  advertised name as a literal "<name>: " text prefix INSIDE the same
//  MAX_TEXT_LEN-bounded encrypted body, before the user's own typed text —
//  confirmed against MeshCore's own payload-format docs ("the message will
//  be of the form <sender name>: <message body>") and independently
//  corroborated by meshcore_py's and meshmonitor's own channel-message
//  parsing, both of which split incoming channel text on a firmware-added
//  "Name: " prefix rather than a client-sent one. Direct messages carry
//  real sender identity from their encryption keys (no prefix needed);
//  Room messages carry a structured author prefix from the Room Server
//  itself (PersistedMessage.roomAuthorPrefixHex) — only channel broadcasts
//  spend text budget identifying the sender this way.
//

import Foundation

enum MeshMessageLimits {
    /// Maximum UTF-8 bytes of message text the firmware can fit into one
    /// over-the-air packet — direct, room, and channel messages alike
    /// (before the channel-specific sender-name prefix below is counted).
    static let maxTextBytes = 160

    static func byteCount(for text: String) -> Int {
        text.utf8.count
    }

    static func isWithinLimit(_ text: String) -> Bool {
        byteCount(for: text) <= maxTextBytes
    }

    /// The real budget left for a channel message's own typed text, after
    /// the firmware's own "<name>: " prefix is accounted for. `name` should
    /// be the connected node's own currently-advertised name — whatever the
    /// firmware will actually prepend, not a cached or display-only value.
    static func maxTextBytes(forChannelSenderName name: String) -> Int {
        max(0, maxTextBytes - name.utf8.count - 2) // 2 = ": "
    }

    static func isWithinChannelLimit(_ text: String, senderName: String) -> Bool {
        byteCount(for: text) <= maxTextBytes(forChannelSenderName: senderName)
    }
}
