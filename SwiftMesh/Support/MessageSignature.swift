//
//  MessageSignature.swift
//  SwiftMesh
//
//  Verifies a signature made with a MeshCore node's identity key (the
//  Device tab's "Sign With Node Key", or any other client's equivalent).
//  Node keys are Ed25519 and the firmware signs the raw bytes it's given —
//  MeshCoreAuthToken already relies on exactly that to check broker tokens.
//
//  There's no MeshCore convention for carrying a signature inside a chat
//  message (64 bytes is most of a ~160-byte packet), so SwiftMesh doesn't
//  invent one: a signature is shared alongside the text, and checked here.
//

import Foundation
import CryptoKit
import MeshCore

enum MessageSignature {
    enum Result: Equatable {
        case valid
        case invalid
        case malformedSignature
        case malformedPublicKey
    }

    /// Accepts the signature as hex (what Sign With Node Key shares) or
    /// base64/base64url, ignoring whitespace and a leading "0x".
    static func decodeSignature(_ text: String) -> Data? {
        decodeBytes(text, expectedCount: 64)
    }

    /// Accepts a full 32-byte public key as hex or base64.
    static func decodePublicKey(_ text: String) -> Data? {
        decodeBytes(text, expectedCount: 32)
    }

    static func verify(text: String, signature: String, publicKey: String) -> Result {
        guard let signatureData = decodeSignature(signature) else { return .malformedSignature }
        guard let keyData = decodePublicKey(publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else { return .malformedPublicKey }
        return key.isValidSignature(signatureData, for: Data(text.utf8)) ? .valid : .invalid
    }

    private static func decodeBytes(_ text: String, expectedCount: Int) -> Data? {
        var cleaned = text.filter { !$0.isWhitespace }
        if cleaned.lowercased().hasPrefix("0x") { cleaned.removeFirst(2) }
        if cleaned.count == expectedCount * 2, let hex = Data(hexString: cleaned), hex.count == expectedCount {
            return hex
        }
        var base64 = cleaned.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        if let data = Data(base64Encoded: base64), data.count == expectedCount { return data }
        return nil
    }
}
