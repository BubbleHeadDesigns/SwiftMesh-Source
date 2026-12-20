//
//  MeshCoreAuthToken.swift
//  SwiftMesh
//
//  The device-signing password the public MeshCore MQTT brokers expect
//  (LetsMesh and the others in MeshCoreBrokerPreset). Built from the
//  format published by the broker project itself
//  (github.com/michaelhart/meshcore-mqtt-broker) and the MIT-licensed
//  packet logger that talks to it (github.com/Cisien/meshcoretomqtt,
//  auth_token.py):
//
//      base64url(header) "." base64url(claims) "." HEX(signature)
//
//  header is {"alg":"Ed25519","typ":"JWT"}, the claims carry the node's
//  public key (uppercase hex), the broker hostname as `aud`, and
//  `iat`/`exp` in Unix seconds. The Ed25519 signature covers the ASCII
//  bytes of the first two parts joined by "." and, unlike a standard JWT,
//  is written as uppercase hex rather than base64url.
//
//  The node signs, not the phone: MeshCore stores its private key in a
//  form ordinary Ed25519 libraries (CryptoKit included) can't sign with,
//  and keeping the key on the radio is better anyway. The signature is
//  still checked here against the node's public key before the token is
//  used, so a node that signs some other way fails loudly instead of
//  sending the broker a token it will reject.
//

import Foundation
import CryptoKit

enum MeshCoreAuthToken {
    /// How long a token stays valid. The broker re-checks it only at
    /// CONNECT, so this just bounds how long a leaked token is useful.
    static let defaultLifetime: TimeInterval = 24 * 60 * 60

    enum TokenError: LocalizedError {
        case invalidPublicKey
        case signingFailed
        case signatureMismatch

        var errorDescription: String? {
            switch self {
            case .invalidPublicKey:
                "The node's public key isn't a valid 32-byte Ed25519 key."
            case .signingFailed:
                "The node didn't return a signature. Check that it's connected and try again."
            case .signatureMismatch:
                "The node's signature didn't verify against its public key, so the broker would reject it. Try again; if it keeps happening, reconnect the radio."
            }
        }
    }

    private struct Header: Encodable {
        let alg = "Ed25519"
        let typ = "JWT"
    }

    private struct Claims: Encodable {
        let publicKey: String
        let aud: String
        let iat: Int
        let exp: Int
    }

    /// The `header.claims` string the node signs.
    static func signingInput(publicKey: Data, audience: String, issuedAt: Date, lifetime: TimeInterval = defaultLifetime) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let iat = Int(issuedAt.timeIntervalSince1970)
        let claims = Claims(
            publicKey: publicKey.hexString.uppercased(),
            aud: audience,
            iat: iat,
            exp: iat + Int(lifetime)
        )
        let header = try encoder.encode(Header())
        let body = try encoder.encode(claims)
        return "\(base64URL(header)).\(base64URL(body))"
    }

    static func assemble(signingInput: String, signature: Data) -> String {
        "\(signingInput).\(signature.hexString.uppercased())"
    }

    static func verifies(signature: Data, signingInput: String, publicKey: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: Data(signingInput.utf8))
    }

    /// Builds a token, asking `sign` (normally the connected node) for the
    /// signature and verifying it before returning.
    static func make(
        publicKey: Data,
        audience: String,
        issuedAt: Date = .now,
        lifetime: TimeInterval = defaultLifetime,
        sign: (Data) async -> Data?
    ) async throws -> String {
        guard publicKey.count == 32 else { throw TokenError.invalidPublicKey }
        let input = try signingInput(publicKey: publicKey, audience: audience, issuedAt: issuedAt, lifetime: lifetime)
        // One retry: a signature that doesn't verify is most likely a reply
        // meant for another signing request, and asking again fixes it.
        for _ in 0..<2 {
            guard let signature = await sign(Data(input.utf8)) else { throw TokenError.signingFailed }
            if verifies(signature: signature, signingInput: input, publicKey: publicKey) {
                return assemble(signingInput: input, signature: signature)
            }
        }
        throw TokenError.signatureMismatch
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
