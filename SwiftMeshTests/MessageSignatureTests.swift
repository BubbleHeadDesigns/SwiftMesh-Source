//
//  MessageSignatureTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
import CryptoKit
import MeshCore
@testable import SwiftMesh

struct MessageSignatureTests {
    private let key = Curve25519.Signing.PrivateKey()
    private var publicKeyHex: String { key.publicKey.rawRepresentation.hexString }
    private let text = "Net check-in 19:00, KF4VE"

    @Test func validHexSignatureVerifies() throws {
        let signature = try key.signature(for: Data(text.utf8)).hexString
        #expect(MessageSignature.verify(text: text, signature: signature, publicKey: publicKeyHex) == .valid)
    }

    @Test func base64SignatureAndSpacedKeyVerify() throws {
        let signature = try key.signature(for: Data(text.utf8)).base64EncodedString()
        let spacedKey = publicKeyHex.enumerated().map { $0.offset % 8 == 7 ? "\($0.element) " : "\($0.element)" }.joined()
        #expect(MessageSignature.verify(text: text, signature: signature, publicKey: spacedKey) == .valid)
    }

    @Test func alteredTextFails() throws {
        let signature = try key.signature(for: Data(text.utf8)).hexString
        #expect(MessageSignature.verify(text: text + ".", signature: signature, publicKey: publicKeyHex) == .invalid)
    }

    @Test func wrongKeyFails() throws {
        let signature = try key.signature(for: Data(text.utf8)).hexString
        let otherKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.hexString
        #expect(MessageSignature.verify(text: text, signature: signature, publicKey: otherKey) == .invalid)
    }

    @Test func malformedInputsAreReported() {
        #expect(MessageSignature.verify(text: text, signature: "abc", publicKey: publicKeyHex) == .malformedSignature)
        let signature = String(repeating: "ab", count: 64)
        #expect(MessageSignature.verify(text: text, signature: signature, publicKey: "abcd") == .malformedPublicKey)
    }
}
