//
//  ContactAddManualViewTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

@Suite("ContactAddManualView.parsePublicKey")
@MainActor
struct ContactAddManualViewTests {
    @Test("a full 32-byte hex key parses")
    func fullKeyParses() {
        let hex = String(repeating: "ab", count: 32)
        let data = ContactAddManualView.parsePublicKey(hex)
        #expect(data?.count == 32)
    }

    @Test("a truncated key (valid hex, wrong length) is rejected")
    func truncatedKeyIsRejected() {
        let hex = String(repeating: "ab", count: 20)
        #expect(ContactAddManualView.parsePublicKey(hex) == nil)
    }

    @Test("an oversized key is rejected")
    func oversizedKeyIsRejected() {
        let hex = String(repeating: "ab", count: 40)
        #expect(ContactAddManualView.parsePublicKey(hex) == nil)
    }

    @Test("non-hex input is rejected")
    func nonHexInputIsRejected() {
        #expect(ContactAddManualView.parsePublicKey("not a key at all") == nil)
    }

    @Test("empty input is rejected")
    func emptyInputIsRejected() {
        #expect(ContactAddManualView.parsePublicKey("") == nil)
    }

    @Test("surrounding whitespace is trimmed before parsing")
    func whitespaceIsTrimmed() {
        let hex = "  " + String(repeating: "ab", count: 32) + "\n"
        #expect(ContactAddManualView.parsePublicKey(hex)?.count == 32)
    }
}
