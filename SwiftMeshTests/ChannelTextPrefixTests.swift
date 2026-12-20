//
//  ChannelTextPrefixTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

@Suite("ChannelTextPrefix")
struct ChannelTextPrefixTests {
    @Test("splits at the first colon-space")
    func splitsAtColonSpace() {
        let parts = ChannelTextPrefix.split("Base: meet at 12:30 ok")
        #expect(parts?.sender == "Base")
        #expect(parts?.body == "meet at 12:30 ok")
    }

    @Test("a colon inside the sender name doesn't split early")
    func colonInName() {
        let parts = ChannelTextPrefix.split("Team:Alpha: on site")
        #expect(parts?.sender == "Team:Alpha")
        #expect(parts?.body == "on site")
    }

    @Test("text without a prefix is returned unchanged")
    func noPrefix() {
        #expect(ChannelTextPrefix.split("12:30 works") == nil)
        #expect(ChannelTextPrefix.body(of: "12:30 works") == "12:30 works")
    }

    @Test("claimed sender parsing uses the same split")
    func claimedSender() {
        #expect(ClaimedChannelSender.parse(from: "Team:Alpha: hello")?.displayName == "Team:Alpha")
        #expect(ClaimedChannelSender.parse(from: "no prefix here") == nil)
    }

    @Test("a sender name that looks like a temperature isn't a weather post")
    func weatherIgnoresSenderName() {
        #expect(!WeatherPostDetector.isWeatherPost(ChannelTextPrefix.body(of: "N0C: anyone on frequency?")))
        #expect(!WeatherPostDetector.isWeatherPost(ChannelTextPrefix.body(of: "Base 2F: checking in")))
    }
}

extension ChannelTextPrefixTests {
    @Test func rejectMultilineSenderLabels() {
        for separator in ["\r", "\r\n", "\u{2028}", "\u{2029}"] {
            #expect(ChannelTextPrefix.split("First" + separator + "Second: hello") == nil)
        }
    }
}
