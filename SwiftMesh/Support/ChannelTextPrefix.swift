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
        guard let separator = text.range(of: ": ") else { return nil }
        let sender = text[..<separator.lowerBound].trimmingCharacters(in: .whitespaces)
        let body = text[separator.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !sender.isEmpty, !sender.contains("\n") else { return nil }
        return (sender, body)
    }

    /// The text without its sender prefix, or the text unchanged.
    static func body(of text: String) -> String {
        split(text)?.body ?? text
    }
}
