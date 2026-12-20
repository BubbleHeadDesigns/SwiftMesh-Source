import Foundation

/// Plain text keeps the quote readable even on clients without reply UI.
enum QuotedReply {
    static func prefix(author: String, body: String) -> String? {
        guard ChannelTextPrefix.validMentionName(author) else { return nil }
        var source = body[...]
        if source.hasPrefix("@["), let end = source.firstIndex(of: "]"),
           ChannelTextPrefix.validMentionName(String(source[..<end].dropFirst(2))) {
            source = source[source.index(after: end)...].drop(while: { $0.isWhitespace })
        }
        guard source.contains(where: { !$0.isWhitespace }) else { return nil }
        let excerpt = source.prefix(10).map { $0.isNewline ? " " : String($0) }.joined()
        let suffix = source.prefix(11).count > 10 ? ".." : ""
        return "@[\(author)]\n>\(excerpt)\(suffix)\n"
    }

    static func inserting(_ prefix: String, into draft: String, limit: Int) -> String? {
        let result = draft.hasPrefix(prefix) ? draft : prefix + draft
        return result.utf8.count <= limit ? result : nil
    }
}
