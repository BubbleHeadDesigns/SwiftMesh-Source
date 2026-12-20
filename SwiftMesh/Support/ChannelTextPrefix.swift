//
//  ChannelTextPrefix.swift
//  SwiftMesh
//
//  Channel messages arrive as "<sender name>: <body>". This is the one
//  place that splits them, at the first ": " (colon plus space), which is
//  how the firmware joins the two. Splitting at a bare ":" broke names
//  that contain a colon and bodies like "12:30 ok".
//

import Foundation

enum ChannelTextPrefix {
    /// Sender and body, or nil when the text has no "name: " prefix.
    static func split(_ text: String) -> (sender: String, body: String)? {
        guard let parts = wireParts(text) else { return nil }
        return (parts.sender.trimmingCharacters(in: .whitespaces),
                parts.body.trimmingCharacters(in: .whitespaces))
    }

    /// References depend on exact whitespace on both sides of the separator.
    static func wireParts(_ text: String) -> (sender: String, body: String)? {
        guard let separator = text.range(of: ": ") else { return nil }
        let sender = String(text[..<separator.lowerBound])
        guard !sender.trimmingCharacters(in: .whitespaces).isEmpty,
              !sender.contains(where: \.isNewline) else { return nil }
        return (sender, String(text[separator.upperBound...]))
    }

    static func validMentionName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty &&
            !name.contains(where: { $0.isNewline || $0 == "[" || $0 == "]" })
    }

    /// The text without its sender prefix, or the text unchanged.
    static func body(of text: String) -> String {
        split(text)?.body ?? text
    }
}
