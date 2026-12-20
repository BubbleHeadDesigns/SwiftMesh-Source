import Foundation
import Testing
@testable import SwiftMesh

@Suite("On-device draft shortening")
struct DraftShortenerTests {
    private let address = ChatDraftAddress(profile: "one", thread: "channel:2", channelIdentity: "key-one")

    private func request(_ text: String, limit: Int = 160) throws -> DraftShortener {
        try #require(DraftShortener(draft: text, address: address, limit: limit))
    }

    @Test func preserveTechnicalDetails() throws {
        let details = "N0CALL/P 35.1234,-83.5678 17:40 UTC 915.5 MHz SF7 -95 dBm https://example.org/a?x=1&b=2"
        let text = "@[Base Team] Can you please relay " + details + " as soon as possible?"
        let draft = try request(text)
        let result = try #require(draft.local)
        #expect(result.text == "@[Base Team] Can you relay " + details + " ASAP?")
        #expect(result.saved == text.utf8.count - result.text.utf8.count)
        #expect(!result.usedModel)
    }

    @Test func quotedLinesAndMentions() throws {
        let prefix = "@[Please Stand By]\n>Please wait as soon as possible\n"
        let draft = try request(prefix + "Please do not move W1ABC.")
        #expect(draft.local?.text == prefix + "do not move W1ABC.")
        #expect(try request("@[Please Stand By] https://example.org/please PLEASE").local == nil)
        #expect(try request("Hi (@[Base please wait])").local == nil)
        #expect(try request("@[Unclosed please wait").local == nil)
    }

    @Test func actualChannelLimitAndWhitespace() throws {
        let limit = MeshMessageLimits.maxTextBytes(forChannelSenderName: "📡 Bob")
        let body = String(repeating: "a", count: limit - 4) + "🌲"
        let text = " \nPlease " + body + "   "
        let draft = try request(text, limit: limit)
        let result = try #require(draft.local)
        #expect(result.saved == 7)
        #expect(result.text.utf8.count == limit)
        #expect(draft.accepted(result, draft: text, address: address, limit: limit, enabled: true) == body)
        let over = try request("Please " + body + "!", limit: limit)
        let tooLong = try #require(over.local)
        #expect(over.accepted(tooLong, draft: over.original, address: address, limit: limit, enabled: true) == nil)
    }

    @Test func staleDraftOrDestination() throws {
        let text = "Please send café details"
        let draft = try request(text, limit: 132)
        let result = try #require(draft.local)
        for changed in [text + "!", " " + text, text.decomposedStringWithCanonicalMapping] {
            #expect(draft.accepted(result, draft: changed, address: address, limit: 132, enabled: true) == nil)
        }
        for other in [ChatDraftAddress(profile: "two", thread: "channel:2", channelIdentity: "key-one"),
                      ChatDraftAddress(profile: "one", thread: "channel:2", channelIdentity: "key-two"),
                      ChatDraftAddress(profile: "one", thread: "direct:abcd")] {
            #expect(draft.accepted(result, draft: text, address: other, limit: 132, enabled: true) == nil)
        }
        #expect(draft.accepted(result, draft: text, address: address, limit: 133, enabled: true) == nil)
        #expect(draft.accepted(result, draft: text, address: address, limit: 132, enabled: false) == nil)
        let second = try request(text, limit: 132)
        #expect(second.accepted(result, draft: text, address: address, limit: 132, enabled: true) == nil)
    }

    @Test func untrustedModelSelections() throws {
        let draft = try request("Please check the map as soon as possible.")
        for invalid in [[], [1, 1], [0], [-1], [3], [Int.max], [Int.min], [2, 999]] {
            #expect(draft.proposal(selecting: invalid, usedModel: true) == nil)
        }
        #expect(draft.proposal(selecting: [2], usedModel: true)?.text == "Please check the map ASAP.")
        #expect(draft.proposal(selecting: [2, 1], usedModel: true)?.text == "check the map ASAP.")
        #expect(try request("Please /command").local == nil)
        #expect(try request("Please s:encoded").local == nil)
    }

    @Test func unsupportedInputs() throws {
        for text in ["", "  \n", "MECP/1 test", "note mecp/1", "s:ABC", "r:abc", "IE4:xyz", "VE3:xyz",
                     "SwM1:xyz", "/command", String(repeating: "🌲", count: 257)] {
            #expect(DraftShortener(draft: text, address: address, limit: 160) == nil)
        }
        #expect(DraftShortener(draft: "hello", address: address, limit: 0) == nil)
        #expect(try request("W1ABC 12.6 V 🌲").local == nil)
    }
}
