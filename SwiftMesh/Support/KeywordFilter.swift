//
//  KeywordFilter.swift
//  SwiftMesh
//
//  Settings › Keyword Filters: incoming messages containing any listed word
//  or phrase are kept but hidden — stored already read, never notified, and
//  left out of chats unless "Show Filtered" is on. Hidden rather than
//  dropped so a too-broad keyword never silently loses traffic. Matching is
//  whole-word and ignores case and accents ("net" doesn't hide "network").
//  MECP emergency reports are never filtered.
//

import Foundation

enum KeywordFilter {
    static let storageKey = "messageKeywordFilters"

    static func keywords(in defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: storageKey) ?? []
    }

    static func setKeywords(_ keywords: [String], in defaults: UserDefaults = .standard) {
        defaults.set(keywords, forKey: storageKey)
    }

    /// The first keyword found in `text`, if any.
    static func matchingKeyword(in text: String, keywords: [String]) -> String? {
        // Regex search ignores .diacriticInsensitive, so fold accents and
        // case out of both sides first.
        let folded = fold(text)
        return keywords.first { keyword in
            let trimmed = fold(keyword.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !trimmed.isEmpty else { return false }
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: trimmed) + "(?![\\p{L}\\p{N}])"
            return folded.range(of: pattern, options: .regularExpression) != nil
        }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Whether an incoming message should be hidden. Emergency reports
    /// always get through, whatever the keyword list says.
    static func shouldFilter(_ text: String, isChannel: Bool, defaults: UserDefaults = .standard) -> Bool {
        let list = keywords(in: defaults)
        guard !list.isEmpty, matchingKeyword(in: text, keywords: list) != nil else { return false }
        return MECPReport.parse(messageText: text, isChannel: isChannel) == nil
    }
}
