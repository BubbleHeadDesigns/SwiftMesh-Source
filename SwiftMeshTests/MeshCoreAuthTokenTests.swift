//
//  MeshCoreAuthTokenTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
import CryptoKit
import MeshCore
@testable import SwiftMesh

struct MeshCoreAuthTokenTests {
    private let key = Curve25519.Signing.PrivateKey()
    private var publicKey: Data { key.publicKey.rawRepresentation }
    private let issuedAt = Date(timeIntervalSince1970: 1_700_000_000)

    private func decode(_ part: Substring) throws -> [String: Any] {
        var base64 = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        let data = try #require(Data(base64Encoded: base64))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func headerAndClaimsMatchTheBrokerFormat() async throws {
        let token = try await MeshCoreAuthToken.make(publicKey: publicKey, audience: "mqtt-us-v1.letsmesh.net", issuedAt: issuedAt) { [key] in
            try? key.signature(for: $0)
        }
        let parts = token.split(separator: ".")
        #expect(parts.count == 3)
        #expect(parts[0] == "eyJhbGciOiJFZDI1NTE5IiwidHlwIjoiSldUIn0")  // {"alg":"Ed25519","typ":"JWT"}
        #expect(!parts[0].contains("=") && !parts[1].contains("="))

        let claims = try decode(parts[1])
        #expect(claims["publicKey"] as? String == publicKey.hexString.uppercased())
        #expect(claims["aud"] as? String == "mqtt-us-v1.letsmesh.net")
        #expect(claims["iat"] as? Int == 1_700_000_000)
        #expect(claims["exp"] as? Int == 1_700_000_000 + Int(MeshCoreAuthToken.defaultLifetime))
    }

    @Test func signatureIsUppercaseHexOverTheFirstTwoParts() async throws {
        let token = try await MeshCoreAuthToken.make(publicKey: publicKey, audience: "mqtt.waev.app", issuedAt: issuedAt) { [key] in
            try? key.signature(for: $0)
        }
        let input = String(token[..<token.lastIndex(of: ".")!])
        let signatureHex = String(token[token.index(after: token.lastIndex(of: ".")!)...])
        #expect(signatureHex.count == 128)
        #expect(signatureHex == signatureHex.uppercased())
        let signature = try #require(Data(hexString: signatureHex))
        #expect(key.publicKey.isValidSignature(signature, for: Data(input.utf8)))
    }

    @Test func rejectsASignatureThatDoesNotVerify() async {
        let otherKey = Curve25519.Signing.PrivateKey()
        await #expect(throws: MeshCoreAuthToken.TokenError.self) {
            _ = try await MeshCoreAuthToken.make(publicKey: publicKey, audience: "mqtt1.meshcore.ca") {
                try? otherKey.signature(for: $0)
            }
        }
    }

    @Test func retriesOnceWhenTheFirstSignatureIsWrong() async throws {
        let attempts = Counter()
        let token = try await MeshCoreAuthToken.make(publicKey: publicKey, audience: "mqtt.meshmapper.net") { [key] data in
            await attempts.increment() == 1 ? Data(repeating: 0, count: 64) : try? key.signature(for: data)
        }
        #expect(await attempts.value == 2)
        #expect(token.split(separator: ".").count == 3)
    }

    @Test func failsWhenTheNodeDoesNotSign() async {
        await #expect(throws: MeshCoreAuthToken.TokenError.self) {
            _ = try await MeshCoreAuthToken.make(publicKey: publicKey, audience: "mqtt1.meshcore.ca") { _ in nil }
        }
    }
}

private actor Counter {
    private(set) var value = 0
    func increment() -> Int {
        value += 1
        return value
    }
}
