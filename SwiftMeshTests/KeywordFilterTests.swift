//
//  KeywordFilterTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

struct KeywordFilterTests {
    @Test func matchesWholeWordsIgnoringCaseAndAccents() {
        #expect(KeywordFilter.matchingKeyword(in: "Weather: 12C, wind NW", keywords: ["weather"]) == "weather")
        #expect(KeywordFilter.matchingKeyword(in: "Café open late", keywords: ["cafe"]) == "cafe")
    }

    @Test func doesNotMatchInsideLongerWords() {
        #expect(KeywordFilter.matchingKeyword(in: "network test", keywords: ["net"]) == nil)
        #expect(KeywordFilter.matchingKeyword(in: "net test", keywords: ["net"]) == "net")
    }

    @Test func matchesPhrasesAndSkipsBlankEntries() {
        #expect(KeywordFilter.matchingKeyword(in: "Join the radio check now", keywords: ["", "  ", "radio check"]) == "radio check")
    }

    @Test func treatsRegexCharactersLiterally() {
        #expect(KeywordFilter.matchingKeyword(in: "price is $5", keywords: ["$5"]) == "$5")
        #expect(KeywordFilter.matchingKeyword(in: "anything", keywords: [".*"]) == nil)
    }

    @Test func emptyListNeverFilters() throws {
        let defaults = try #require(UserDefaults(suiteName: "KeywordFilterTests-\(UUID())"))
        #expect(!KeywordFilter.shouldFilter("weather report", isChannel: true, defaults: defaults))
        KeywordFilter.setKeywords(["weather"], in: defaults)
        #expect(KeywordFilter.shouldFilter("weather report", isChannel: true, defaults: defaults))
    }
}
