import Foundation
import Testing
@testable import SwiftMesh

@Suite("Mesh reaction references")
struct MeshReactionTests {
    // Corrected OffbandMesh/meshcore-client issue 378 public interoperability vector.
    private let body = "It's a hash from MeshCore One for emojis. Looking at how to render better."
    private let timestamp = Date(timeIntervalSince1970: 1_784_871_761.9)

    private func row(_ text: String, outgoing: Bool = false, channel: UInt8? = 1) -> PersistedMessage {
        PersistedMessage(deviceProfileID: "test", kind: channel == nil ? .direct : .channel,
                         peerPublicKeyHex: channel == nil ? "abc" : nil, channelIndex: channel,
                         text: text, senderTimestamp: timestamp, isOutgoing: outgoing)
    }

    @Test func publicVector() {
        #expect(MeshReaction.token(body: body, seconds: 0x6a62fb51) == "dyps6yf0")
        #expect(MeshReaction.outgoing("👍", for: row("A:1: " + body)) == "@[A:1]👍\ndyps6yf0")
        #expect(MeshReaction.outgoing("👍", for: row(body, channel: nil)) == "👍\ndyps6yf0")
    }

    @Test func variantsAndInvalidInputs() {
        for emoji in ["👍🏽", "❤️", "👨‍👩‍👧"] {
            let legacy = MeshReaction.parse("@[Name]" + emoji + "\nDYPS6YFO", channel: true)
            #expect(legacy?.author == "Name")
            #expect(legacy?.token == "dyps6yf0")
            #expect(legacy?.emoji == emoji)
        }
        for invalid in ["1", "hi", "👍👍", ""] {
            #expect(MeshReaction.parse(invalid + "\ndyps6yf0", channel: false) == nil)
        }
        #expect(MeshReaction.parse("👍\ndyps6yf0", channel: true) == nil)
        #expect(MeshReaction.parse("👍@[]\ndyps6yf0", channel: true) == nil)
        #expect(MeshReaction.parse("👍\ndyps6yfu", channel: false) == nil)
        #expect(MeshReaction.outgoing("👍", for: row("Unattributed")) == nil)
        #expect(MeshReaction.outgoing("👍", for: row("Sam: 👍@[Alex]\ndyps6yf0")) == nil)
    }

    @Test func resolvesOnlyUniqueScopedTargets() {
        let reaction = row("Sam: 👍@[Alex]\ndyps6yf0")
        let target = row("Alex: " + body)
        let wrongAuthor = row("Bob: " + body)
        let wrongChannel = row("Alex: " + body, channel: 2)
        let otherRadio = row("Alex: " + body)
        otherRadio.deviceProfileID = "other"
        let others = [wrongAuthor, wrongChannel, otherRadio]
        #expect(MeshReaction.preview(for: reaction, preceding: others[...], ownName: "Me") == nil)
        #expect(MeshReaction.preview(for: reaction, preceding: [target][...], ownName: "Me") == "Sam: 👍  “" + body + "”")
        #expect(MeshReaction.preview(for: reaction, preceding: [target, target][...], ownName: "Me") == nil)
        let dm = row("👍\ndyps6yf0", channel: nil)
        let mine = row(body, outgoing: true, channel: nil)
        #expect(MeshReaction.preview(for: dm, preceding: [mine][...], ownName: nil) != nil)
        mine.isDeletedLocally = true
        #expect(MeshReaction.preview(for: dm, preceding: [mine][...], ownName: nil) == nil)
    }
}

extension MeshReactionTests {
    private func original(_ text: String, dm: Bool = false) -> PersistedMessage {
        let message = row(text, outgoing: dm, channel: dm ? nil : 1)
        message.senderTimestamp = Date(timeIntervalSince1970: 1_700_000_000.9)
        return message
    }

    @Test func compactPeerVectors() {
        // meshcore-open reaction_helper_test.dart plus MC1 whitespace and surrogate boundaries.
        for (author, text, hash) in [("Bob", "hello", "e779"), ("Привет😀", "x", "7fee"),
                                     ("Bob", " hello", "d707"), ("Bob", "abcd🔒", "93af")] {
            let target = original(author + ": " + text)
            let reaction = row("Team:Alpha: r:" + hash + ":b7")
            #expect(MeshReaction.preview(for: reaction, preceding: [target][...], ownName: nil)
                    == "Team:Alpha: 🚀  “" + text + "”")
        }
        let dm = row("r:b5bd:00", channel: nil)
        let sent = original("hi", dm: true)
        #expect(MeshReaction.preview(for: dm, preceding: [sent][...], ownName: nil) == "👍  “hi”")
        sent.isOutgoing = false
        #expect(MeshReaction.preview(for: dm, preceding: [sent][...], ownName: nil) == nil)
    }

    @Test func compactWireGrammar() {
        for text in ["r:E779:00", "r:e779:b8", "r:e779:ff", "r:e779:+1", "r:e779:00 ", "r:e779:00\n", "r:é77:00"] {
            #expect(MeshReaction.parse(text, channel: true) == nil)
        }
        #expect(MeshReaction.outgoing("🔥", for: row("Sam: r:e779:00")) == nil)
        #expect(MeshReaction.parse("r:e779:0b", channel: false)?.emoji == "😂")
    }

    @Test func compactCollisionAndScope() {
        let reaction = row("Sam: r:e779:01")
        let target = original("Bob: hello there")
        let collision = original("Bob: hello again")
        func preview(_ rows: [PersistedMessage]) -> String? {
            MeshReaction.preview(for: reaction, preceding: rows[...], ownName: "Bob")
        }
        #expect(preview([target, collision]) == nil)
        #expect(preview([target]) == "Sam: ❤️  “hello there”")
        #expect(preview([target] + Array(repeating: row("C: filler"), count: 200)) == nil)
        target.isKeywordFiltered = true
        #expect(preview([target]) == nil)
        target.isKeywordFiltered = false
        target.deviceProfileID = "other"
        #expect(preview([target]) == nil)
    }

    @Test func legacyOrderAndKeyChanges() {
        let target = row("Alex: " + body)
        let reaction = row("Sam: @[Alex]👍\ndyps6yf0")
        target.channelFingerprint = Data([1])
        reaction.channelFingerprint = Data([2])
        #expect(MeshReaction.preview(for: reaction, preceding: [target][...], ownName: nil) == nil)
        reaction.channelFingerprint = Data([1])
        #expect(MeshReaction.preview(for: reaction, preceding: [target][...], ownName: nil) != nil)
        target.isKeywordFiltered = true
        #expect(MeshReaction.preview(for: reaction, preceding: [target][...], ownName: nil) == nil)
    }
}

extension MeshReactionTests {
    @Test func compactOwnChannelNameAndMissingIdentity() {
        let sent = original("hello")
        sent.isOutgoing = true
        let reply = row("Sam: r:e779:05")
        #expect(MeshReaction.preview(for: reply, preceding: [sent][...], ownName: "Bob") == "Sam: 🔥  “hello”")
        #expect(MeshReaction.preview(for: reply, preceding: [sent][...], ownName: nil) == nil)
        #expect(MeshReaction.preview(for: reply, preceding: [sent][...], ownName: "Rob") == nil)
        sent.channelIndex = nil
        reply.channelIndex = nil
        #expect(MeshReaction.preview(for: reply, preceding: [sent][...], ownName: "Bob") == nil)
    }
}
