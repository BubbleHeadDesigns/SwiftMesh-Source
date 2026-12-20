//
//  MessagingCenterTextMentionsTests.swift
//  SwiftMeshTests
//
//  Regression coverage for MessagingCenter.textMentions — the check behind
//  "Mentions Only" notifications for channels and Room Server posts. Must
//  catch both the bare "@Name" convention and the bracketed "@[Name]" form
//  this app's own mention autocomplete and tap-to-tag compose (needed for
//  multi-word handles) — a prior bug only matched the bare form, so a
//  mention written BY another SwiftMesh user never triggered this app's
//  Mentions Only alert.
//

import Testing
@testable import SwiftMesh

@Suite("MessagingCenter.textMentions")
@MainActor
struct MessagingCenterTextMentionsTests {
    @Test("bare @Name convention matches case-insensitively")
    func bareMentionMatches() {
        #expect(MessagingCenter.textMentions("KF4VE", in: "hey @KF4VE, are you getting out today?"))
        #expect(MessagingCenter.textMentions("kf4ve", in: "hey @KF4VE, are you getting out today?"))
    }

    @Test("bracketed @[Name] convention matches — needed for multi-word handles")
    func bracketedMentionMatches() {
        #expect(MessagingCenter.textMentions("KF4VE", in: "@[KF4VE] yup, hearing you loud and clear"))
        #expect(MessagingCenter.textMentions("Woody Actual V4", in: "@[Woody Actual V4] copy that"))
    }

    @Test("a message that doesn't mention the name at all does not match")
    func noMentionIsFalse() {
        #expect(!MessagingCenter.textMentions("KF4VE", in: "just chatting about the weather"))
    }

    @Test("mentioning a different name does not match")
    func differentNameIsFalse() {
        #expect(!MessagingCenter.textMentions("KF4VE", in: "@N4RET are you there?"))
        #expect(!MessagingCenter.textMentions("KF4VE", in: "@[N4RET] are you there?"))
    }

    @Test("an empty own-name never matches, even against literal \"@\" text")
    func emptyNameIsAlwaysFalse() {
        #expect(!MessagingCenter.textMentions("", in: "@ nobody in particular"))
    }

    @Test("trailing punctuation right after the mention still counts")
    func trailingPunctuationStillMatches() {
        #expect(MessagingCenter.textMentions("KF4VE", in: "@KF4VE! got your last transmission"))
    }

    @Test("a longer handle that starts with the name is not a mention")
    func longerHandleIsNotAMention() {
        #expect(!MessagingCenter.textMentions("Bob", in: "@Bobby are you there?"))
        #expect(MessagingCenter.textMentions("Bob", in: "@Bob, are you there?"))
        #expect(MessagingCenter.textMentions("Bob", in: "ping @bob"))
    }

    @Test("an emoji name matches with or without the emoji presentation selector")
    func emojiVariationSelectorIgnored() {
        let withSelector = "\u{2693}\u{FE0F}STS T096"
        let without = "\u{2693}STS T096"
        #expect(MessagingCenter.textMentions(withSelector, in: "@[\(without)] are you on?"))
        #expect(MessagingCenter.textMentions(without, in: "@[\(withSelector)] are you on?"))
        #expect(MessagingCenter.textMentions(withSelector, in: "@[\(withSelector)] are you on?"))
    }

    @Test("stray whitespace around the node's own name doesn't stop a match")
    func ownNameTrimmed() {
        #expect(MessagingCenter.textMentions("STS T096 ", in: "@[STS T096] copy"))
    }
}

