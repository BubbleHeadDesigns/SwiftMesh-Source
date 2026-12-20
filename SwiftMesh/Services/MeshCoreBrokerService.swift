//
//  MeshCoreBrokerService.swift
//  SwiftMesh
//
//  Connects to the configured public MeshCore MQTT broker (LetsMesh and
//  the other device-signing presets, see MeshCoreBrokerPreset) as this
//  node's own identity, over MQTT-over-WebSocket. Used by Settings' "Test
//  Connection" (CONNECT, check CONNACK, DISCONNECT, nothing published) and
//  by the opt-in packet-logger uplink (MeshCoreUplinkService).
//
//  The password is normally a token the connected node signs on the spot
//  (MeshCoreAuthToken), with the broker hostname as its audience. A pasted
//  token is still accepted when that's switched off in Settings.
//

import Foundation

enum MeshCoreBrokerService {
    /// A node-signing function: the bytes to sign in, the 64-byte Ed25519
    /// signature out, or nil if the node didn't answer.
    typealias Signer = @Sendable (Data) async -> Data?

    struct Endpoint {
        let host: String
        let port: UInt16
        let wsPath: String
        let keepAliveSeconds: UInt16
    }

    /// The broker to connect to, from the saved preset or custom fields.
    static func endpoint() throws -> Endpoint {
        let preset = MeshCoreBrokerSettingsStore.preset
        let host = preset.connection.host ?? MeshCoreBrokerSettingsStore.customHost
        guard !host.isEmpty else { throw TestError.missingHost }
        let isCustom = preset == .custom
        return Endpoint(
            host: host,
            port: isCustom ? UInt16(clamping: MeshCoreBrokerSettingsStore.customPort) : preset.connection.port,
            wsPath: isCustom ? MeshCoreBrokerSettingsStore.customWSPath : preset.connection.wsPath,
            keepAliveSeconds: preset.connection.keepAliveSeconds
        )
    }

    /// The MQTT password for `endpoint`: a freshly node-signed token, or the
    /// pasted one when node signing is off.
    static func password(for endpoint: Endpoint, publicKey: Data, sign: Signer?) async throws -> String {
        if MeshCoreBrokerSettingsStore.signsTokenWithNode {
            guard let sign else { throw TestError.nodeNotConnected }
            return try await MeshCoreAuthToken.make(publicKey: publicKey, audience: endpoint.host, sign: sign)
        }
        let token = MeshCoreBrokerSettingsStore.deviceSigningToken
        guard !token.isEmpty else { throw TestError.missingToken }
        return token
    }

    /// Opens an authenticated connection and returns the connected client.
    static func connect(publicKey: Data, sign: Signer?, will: MQTTClient.Will? = nil) async throws -> MQTTClient {
        let endpoint = try endpoint()
        let password = try await password(for: endpoint, publicKey: publicKey, sign: sign)
        let client = MQTTClient()
        do {
            try await client.connect(
                host: endpoint.host,
                port: endpoint.port,
                useTLS: true,
                transport: .webSocket(path: endpoint.wsPath),
                clientID: "swiftmesh-\(UUID().uuidString.prefix(8))",
                username: MeshCoreBrokerPreset.deviceSigningUsername(publicKeyHex: publicKey.hexString),
                password: password,
                keepAliveSeconds: endpoint.keepAliveSeconds,
                will: will
            )
        } catch {
            await client.disconnect()
            throw error
        }
        return client
    }

    /// `publicKey` is this node's own 32-byte MeshCore public key, required:
    /// the device-signing username is derived from it, and MQTT 3.1.1 only
    /// sends a password alongside a username.
    static func testConnection(publicKey: Data?, sign: Signer?) async throws {
        guard let publicKey, !publicKey.isEmpty else { throw TestError.missingPublicKey }
        let client = try await connect(publicKey: publicKey, sign: sign)
        await client.disconnect()
    }

    enum TestError: LocalizedError {
        case missingPublicKey
        case missingHost
        case missingToken
        case nodeNotConnected

        var errorDescription: String? {
            switch self {
            case .missingPublicKey:
                "No device public key yet. Connect your MeshCore radio once so SwiftMesh can derive the v1_ username."
            case .missingHost:
                "No broker host set. Pick a preset with a known host, or enter one."
            case .missingToken:
                "No device-signing token set. Paste a token, or turn on Sign With Node."
            case .nodeNotConnected:
                "Connect your MeshCore radio so it can sign the broker token."
            }
        }
    }
}
