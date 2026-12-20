//
//  LinkSafetyTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

struct LinkSafetyTests {
    private func concerns(_ string: String, blocked: [String] = []) throws -> [LinkSafety.Concern] {
        LinkSafety.concerns(for: try #require(URL(string: string)), blockedDomains: blocked)
    }

    @Test func ordinaryHTTPSLinkIsClean() throws {
        #expect(try concerns("https://meshcore.co.uk/flasher").isEmpty)
    }

    @Test func blockedDomainMatchesSubdomainsButNotLookalikeSuffixes() throws {
        #expect(try concerns("https://login.evil.example/x", blocked: ["evil.example"]) == [.blockedDomain("evil.example")])
        #expect(try concerns("https://notevil.example/x", blocked: ["evil.example"]).isEmpty)
    }

    @Test func flagsPhishingTricks() throws {
        #expect(try concerns("https://xn--pple-43d.com").contains(.lookalikeDomain))
        #expect(try concerns("https://192.168.4.20/login").contains(.ipAddressHost))
        #expect(try concerns("https://paypal.com@evil.example/").contains(.hiddenCredentials))
        #expect(try concerns("https://bit.ly/abc").contains(.shortener))
        #expect(try concerns("http://example.com").contains(.unencrypted))
        #expect(try concerns("https://example.com:8443/").contains(.unusualPort))
        #expect(try concerns("https://example.com/update.APK").contains(.riskyDownload("apk")))
    }

    @Test func normalizesTypedDomains() {
        #expect(LinkSafety.normalizedDomain("https://WWW.Evil.Example/path") == "evil.example")
        #expect(LinkSafety.normalizedDomain(" evil.example. ") == "evil.example")
        #expect(LinkSafety.normalizedDomain("not a domain") == nil)
    }
}
