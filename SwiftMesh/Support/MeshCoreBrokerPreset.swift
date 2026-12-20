//
//  MeshCoreBrokerPreset.swift
//  SwiftMesh
//
//  Connection parameters for the public MeshCore MQTT brokers. Every preset
//  is device-signing: username `v1_<64-hex uppercase public key>`, password
//  a JWT whose `aud` claim is the connect hostname (see MeshCoreAuthToken,
//  signed by the connected node; a pasted token remains as a fallback).
//
//  Sources, all independent of mesh-client's code (clean-room):
//  - WebSocket paths and keepalives: mesh-client's operator documentation
//    (docs/letsmesh-mqtt-auth.md). LetsMesh US on /ws was confirmed live.
//  - Hostnames: the broker presets of meshcore-packet-capture
//    (github.com/agessaman/meshcore-packet-capture, MIT), which observers
//    use against these brokers today, plus the LetsMesh onboarding page.
//    EastMesh isn't in that set, so its host is left for the user to enter.
//  Test Connection is the check that a given host and path really work.
//

import Foundation

enum MeshCoreBrokerPreset: String, CaseIterable, Identifiable, Hashable {
    case letsMeshUS
    case letsMeshEU
    case meshMapper
    case meshOMatic
    case coloradoMesh
    case waev
    case meshatSE
    case meshCoreCAPrimary
    case meshCoreCABackup
    case eastMesh
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .letsMeshUS: "LetsMesh (US)"
        case .letsMeshEU: "LetsMesh (EU)"
        case .meshMapper: "MeshMapper"
        case .meshOMatic: "MeshOMatic"
        case .coloradoMesh: "Colorado Mesh"
        case .waev: "Waev"
        case .meshatSE: "Meshat.se"
        case .meshCoreCAPrimary: "MeshCore.CA (Primary)"
        case .meshCoreCABackup: "MeshCore.CA (Backup)"
        case .eastMesh: "EastMesh"
        case .custom: "Custom"
        }
    }

    var connection: Connection {
        switch self {
        case .letsMeshUS:
            Connection(host: "mqtt-us-v1.letsmesh.net", port: 443, wsPath: "/ws", keepAliveSeconds: 60)
        case .letsMeshEU:
            Connection(host: "mqtt-eu-v1.letsmesh.net", port: 443, wsPath: "/ws", keepAliveSeconds: 60)
        case .meshMapper:
            Connection(host: "mqtt.meshmapper.net", port: 443, wsPath: "/ws", keepAliveSeconds: 30)
        case .meshOMatic:
            // Its preset names /mqtt and a 55 s keepalive explicitly.
            Connection(host: "us-east.meshomatic.net", port: 443, wsPath: "/mqtt", keepAliveSeconds: 55)
        case .coloradoMesh:
            Connection(host: "mqtt.meshcore.coloradomesh.org", port: 443, wsPath: "/ws", keepAliveSeconds: 30)
        case .waev:
            Connection(host: "mqtt.waev.app", port: 443, wsPath: "/mqtt", keepAliveSeconds: 30)
        case .meshatSE:
            Connection(host: "meshcore-mqtt.meshat.se", port: 443, wsPath: "/mqtt", keepAliveSeconds: 30)
        case .meshCoreCAPrimary:
            Connection(host: "mqtt1.meshcore.ca", port: 443, wsPath: "/mqtt", keepAliveSeconds: 30)
        case .meshCoreCABackup:
            Connection(host: "mqtt2.meshcore.ca", port: 443, wsPath: "/mqtt", keepAliveSeconds: 30)
        case .eastMesh:
            Connection(host: nil, port: 443, wsPath: "/mqtt", keepAliveSeconds: 30)
        case .custom:
            Connection(host: nil, port: 443, wsPath: "/ws", keepAliveSeconds: 30)
        }
    }

    struct Connection {
        /// `nil` when no source this project trusts gives the hostname; the
        /// user enters it from their operator's documentation.
        let host: String?
        let port: UInt16
        let wsPath: String
        let keepAliveSeconds: UInt16
    }

    /// The operator's page for observers. None of these brokers has an
    /// account sign-up for MQTT itself (the node's key is the login), but
    /// each operator documents its region codes, map and any account
    /// linking (Waev, for one, ties observers to an email address).
    var websiteURL: URL? {
        switch self {
        case .letsMeshUS, .letsMeshEU: URL(string: "https://analyzer.letsmesh.net/observer/onboard")
        case .meshMapper: URL(string: "https://meshmapper.net")
        case .meshOMatic: URL(string: "https://map.meshomatic.net")
        case .coloradoMesh: URL(string: "https://meshcore.coloradomesh.org")
        case .waev: URL(string: "https://waev.app")
        case .meshatSE: URL(string: "https://meshat.se")
        case .meshCoreCAPrimary, .meshCoreCABackup: URL(string: "https://meshcore.ca")
        case .eastMesh: URL(string: "https://eastmesh.au")
        case .custom: nil
        }
    }

    /// Device-signing username: `v1_<64-hex uppercase public key>`, per the
    /// shared contract every preset here uses.
    static func deviceSigningUsername(publicKeyHex: String) -> String {
        "v1_\(publicKeyHex.uppercased())"
    }
}
