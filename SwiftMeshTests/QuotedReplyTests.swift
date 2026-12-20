import Testing
@testable import SwiftMesh

@Suite("Quoted reply drafts")
struct QuotedReplyTests {
    @Test func preview() {
        #expect(QuotedReply.prefix(author: "Field Team", body: "@[Sam]  abcdefghijk") == "@[Field Team]\n>abcdefghij..\n")
        #expect(QuotedReply.prefix(author: "A", body: "1234567890") == "@[A]\n>1234567890\n")
        #expect(QuotedReply.prefix(author: "A", body: "Hi\nthere") == "@[A]\n>Hi there\n")
        #expect(QuotedReply.prefix(author: "A]", body: "text") == nil)
        #expect(QuotedReply.prefix(author: "A", body: "@[Sam] ") == nil)
    }

    @Test func draftBudget() throws {
        let prefix = try #require(QuotedReply.prefix(author: "A", body: "🇺🇸👍🏽"))
        let draft = "café"
        let count = prefix.utf8.count + draft.utf8.count
        #expect(QuotedReply.inserting(prefix, into: draft, limit: count) == prefix + draft)
        #expect(QuotedReply.inserting(prefix, into: prefix + draft, limit: count) == prefix + draft)
        #expect(QuotedReply.inserting(prefix, into: draft, limit: count - 1) == nil)
    }
}

extension QuotedReplyTests {
    @Test func malformedMentionsStayLiteral() {
        for text in ["@[] hi", "@[ ] hi", "@[[x] hi"] {
            #expect(QuotedReply.prefix(author: "A", body: text) == "@[A]\n>" + text + "\n")
        }
        #expect(QuotedReply.prefix(author: "A", body: " \t ") == nil)
        #expect(QuotedReply.prefix(author: "A", body: "@[a\r\nb] hi") == "@[A]\n>@[a b] hi\n")
    }
}

extension QuotedReplyTests {
    @Test func channelBudgetCountsSenderAndWholeGraphemes() throws {
        let sender = "🚲 Team"
        let limit = MeshMessageLimits.maxTextBytes(forChannelSenderName: sender)
        let prefix = try #require(QuotedReply.prefix(author: "M:1", body: "123456789👩🏽‍🚀x"))
        #expect(prefix == "@[M:1]\n>123456789👩🏽‍🚀..\n")
        let draft = String(repeating: "a", count: limit - prefix.utf8.count)
        #expect(QuotedReply.inserting(prefix, into: draft, limit: limit) == prefix + draft)
        #expect(QuotedReply.inserting(prefix, into: draft + "a", limit: limit) == nil)
    }
}
