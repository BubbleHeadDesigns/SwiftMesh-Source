import CryptoKit
import Foundation

/// MC1 and MeshCore Open reactions are ordinary text messages. Keep the original row
/// (including delivery status) even when we can render a matching excerpt.
struct MeshReaction: Equatable {
    let emoji: String
    let author: String?
    let token: String

    private static let alphabet = Array("0123456789abcdefghjkmnpqrstvwxyz".utf8)

    static func token(body: String, seconds: UInt32) -> String {
        var bytes = Data(body.utf8)
        withUnsafeBytes(of: seconds.littleEndian) { bytes.append(contentsOf: $0) }
        let bits = SHA256.hash(data: bytes).prefix(5).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let symbols = (0..<8).reversed().map { alphabet[Int((bits >> ($0 * 5)) & 31)] }
        return String(decoding: symbols, as: UTF8.self)
    }

    private static func validEmoji(_ text: String) -> Bool {
        guard text.count == 1, let first = text.unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation ||
            (first.properties.isEmoji && text.unicodeScalars.count > 1)
    }

    static func parse(_ body: String, channel: Bool) -> Self? {
        if body.hasPrefix("r:") {
            guard body.utf8.count == 9 else { return nil }
            let bytes = Array(body.utf8)
            guard bytes[6] == 0x3a else { return nil }
            let hash = String(decoding: bytes[2..<6], as: UTF8.self)
            let index = String(decoding: bytes[7...], as: UTF8.self)
            guard (hash + index).utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let slot = Int(index, radix: 16), OpenReaction.emojis.indices.contains(slot) else { return nil }
            return Self(emoji: OpenReaction.emojis[slot], author: nil, token: hash)
        }
        let lines = body.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard lines.count == 2, lines[1].utf8.count == 8, lines[1].utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let hash = lines[1].lowercased().map { char -> Character in
            switch char {
            case "o": "0"
            case "l", "i": "1"
            default: char
            }
        }
        let canonical = String(hash)
        guard canonical.utf8.allSatisfy(alphabet.contains) else { return nil }
        var emoji = String(lines[0])
        var author: String?
        if channel {
            guard let start = emoji.range(of: "@["), let end = emoji[start.upperBound...].firstIndex(of: "]"),
                  start.lowerBound == emoji.startIndex || end == emoji.index(before: emoji.endIndex) else { return nil }
            let label = String(emoji[start.upperBound..<end])
            guard ChannelTextPrefix.validMentionName(label) else { return nil }
            author = label
            emoji.removeSubrange(start.lowerBound...end)
        }
        guard validEmoji(emoji) else { return nil }
        return Self(emoji: emoji, author: author, token: canonical)
    }

    private static func parts(_ message: PersistedMessage, ownName: String?) -> (author: String?, body: String)? {
        guard message.kind != .room, message.imageTransferID == nil, !message.text.isEmpty,
              !message.isDeletedLocally, !message.isKeywordFiltered else { return nil }
        if message.kind == .direct { return (nil, message.text) }
        if message.isOutgoing {
            guard let ownName, !ownName.isEmpty else { return nil }
            return (ownName, message.text)
        }
        guard let parts = ChannelTextPrefix.wireParts(message.text) else { return nil }
        return (parts.sender, parts.body)
    }

    private static func seconds(_ date: Date) -> UInt32? {
        UInt32(exactly: date.timeIntervalSince1970.rounded(.down))
    }

    static func outgoing(_ emoji: String, for message: PersistedMessage) -> String? {
        guard !message.isOutgoing, validEmoji(emoji), let parts = parts(message, ownName: nil),
              !parts.body.isEmpty, let stamp = seconds(message.senderTimestamp),
              parse(parts.body, channel: message.kind == .channel) == nil else { return nil }
        if let author = parts.author, !ChannelTextPrefix.validMentionName(author) { return nil }
        let mention = parts.author.map { "@[\($0)]" } ?? ""
        return mention + emoji + "\n" + token(body: parts.body, seconds: stamp)
    }

    /// Only scan for actual reaction-shaped rows. A token is a reference,
    /// never proof of sender identity. Leave unmatched or ambiguous text intact.
    static func preview(for row: PersistedMessage, preceding: ArraySlice<PersistedMessage>, ownName: String?) -> String? {
        guard row.text.contains("\n") || row.text.hasPrefix("r:") || row.text.contains(": r:"),
              row.kind == .direct ? row.peerPublicKeyHex?.isEmpty == false : row.channelIndex != nil,
              let payload = parts(row, ownName: ownName),
              let reaction = parse(payload.body, channel: row.kind == .channel) else { return nil }
        var excerpt: String?
        let compact = reaction.token.utf8.count == 4
        for target in preceding.suffix(compact ? 200 : 500) {
            guard target.deviceProfileID == row.deviceProfileID, target.threadID == row.threadID,
                  row.kind != .direct || target.isOutgoing != row.isOutgoing,
                  row.kind != .channel || target.channelFingerprint == row.channelFingerprint,
                  let source = parts(target, ownName: ownName), !source.body.isEmpty,
                  compact || source.author == reaction.author,
                  let stamp = seconds(target.senderTimestamp) else { continue }
            let reference = compact
                ? OpenReaction.hash(seconds: stamp, author: source.author, body: source.body)
                : token(body: source.body, seconds: stamp)
            guard reference == reaction.token else { continue }
            guard excerpt == nil else { return nil }
            excerpt = String(source.body.prefix(80))
        }
        guard let excerpt else { return nil }
        let sender = !row.isOutgoing ? payload.author.map { "\($0): " } ?? "" : ""
        return sender + reaction.emoji + "  “" + excerpt + "”"
    }
}

/// Receive only. MeshCore Open uses the low 16 bits of Dart's native string hash.
private enum OpenReaction {
    static func hash(seconds: UInt32, author: String?, body: String) -> String {
        // The fifth UTF-16 unit may be half a surrogate pair. Never round-trip it through String.
        var units = Array(String(seconds).utf16)
        if let author { units.append(contentsOf: author.utf16) }
        units.append(contentsOf: body.utf16.prefix(5))
        var value: UInt32 = 0
        for unit in units {
            value &+= UInt32(unit)
            value &+= value << 10
            value ^= value >> 6
        }
        value &+= value << 3
        value ^= value >> 11
        value &+= value << 15
        value &= 0x3fff_ffff
        return String(format: "%04x", value == 0 ? 1 : value & 0xffff)
    }

    // zjs81/meshcore-open @ 615b263b, lib/widgets/emoji_picker.dart.
    // MIT notice in ChatCompression.swift. Duplicate entries have distinct wire indices.
    static let emojis = [
        "👍", "❤️", "😂", "🎉", "👏", "🔥", "😀", "😃",
        "😄", "😁", "😅", "😂", "🤣", "😊", "😇", "🙂",
        "🙃", "😉", "😌", "😍", "🥰", "😘", "😗", "😙",
        "😚", "😋", "😛", "😝", "😜", "🤪", "🤨", "🧐",
        "🤓", "😎", "🥸", "🤩", "🥳", "😏", "😒", "😞",
        "😔", "😟", "😕", "🙁", "😣", "😖", "😫", "😩",
        "🥺", "😢", "😭", "😤", "😠", "😡", "🤬", "🤯",
        "😳", "🥵", "🥶", "😱", "😨", "😰", "😥", "😓",
        "🤗", "🤔", "🤭", "🤫", "🤥", "😶", "👍", "👎",
        "👊", "✊", "🤛", "🤜", "🤞", "✌️", "🤟", "🤘",
        "👌", "🤌", "🤏", "👈", "👉", "👆", "👇", "☝️",
        "👋", "🤚", "🖐️", "✋", "🖖", "👏", "🙌", "👐",
        "🤲", "🤝", "🙏", "✍️", "💅", "🤳", "💪", "❤️",
        "🧡", "💛", "💚", "💙", "💜", "🖤", "🤍", "🤎",
        "💔", "❤️‍🔥", "❤️‍🩹", "💕", "💞", "💓", "💗", "💖",
        "💘", "💝", "💟", "💌", "💢", "💥", "💫", "💦",
        "💨", "🕳️", "💬", "👁️‍🗨️", "🗨️", "🗯️", "💭", "🎉",
        "🎊", "🎈", "🎁", "🎀", "🪅", "🪆", "🏆", "🥇",
        "🥈", "🥉", "⚽", "⚾", "🥎", "🏀", "🏐", "🏈",
        "🏉", "🎾", "🥏", "🎳", "🏏", "🏑", "🏒", "🥍",
        "🏓", "🏸", "🥊", "🥋", "🥅", "⛳", "🔥", "⭐",
        "🌟", "✨", "⚡", "💡", "🔦", "🏮", "🪔", "📱",
        "💻", "⌚", "📷", "📺", "📻", "🎵", "🎶", "🚀",
    ]
}
