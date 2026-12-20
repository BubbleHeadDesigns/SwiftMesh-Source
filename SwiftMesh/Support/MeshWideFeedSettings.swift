//
//  MeshWideFeedSettings.swift
//  SwiftMesh
//
//  Where Show Mesh-Wide Traffic reads other observers' packets from
//  (Map Options › Mesh-Wide Traffic Source). See MeshWideTrafficService.
//
//  - Public read feeds: brokers whose operators publish a shared,
//    read-only login for exactly this. Comchan is the one verified (it
//    delivered ~15 packets a second from ~130 observers, Texas and the Gulf
//    South, when tested on 2026-12-08). Other community brokers' shared
//    logins tested publish-only (NashMesh accepted the subscription but
//    delivered nothing), so they aren't offered as presets.
//  - Custom: any broker you have a login for.
//  - Your MeshCore MQTT Network sign-in (LetsMesh and the other
//    device-signing brokers): their broker refuses reads from a node's own
//    sign-in today; kept for if an operator allows it.
//

import Foundation

enum MeshWideFeedSettings {
    enum Source: String, CaseIterable, Identifiable {
        case comchan
        case custom
        case meshCoreNetwork

        var id: String { rawValue }

        var title: LocalizedStringResource {
            switch self {
            case .comchan: "Comchan (Texas & Gulf South)"
            case .custom: "Custom Broker"
            case .meshCoreNetwork: "My MeshCore MQTT Network Sign-In"
            }
        }
    }

    struct Broker: Equatable {
        let host: String
        let port: UInt16
        let useTLS: Bool
        let username: String
        let password: String
    }

    static let sourceKey = "meshWideFeedSource"
    static let regionsKey = "meshWideFeedRegions"
    static let customHostKey = "meshWideFeedCustomHost"
    static let customPortKey = "meshWideFeedCustomPort"
    static let customTLSKey = "meshWideFeedCustomTLS"
    static let customUsernameKey = "meshWideFeedCustomUsername"
    private static let keychainService = "dev.swiftmesh.meshwidefeed"
    private static let keychainAccount = "custom-password"

    /// Published by Comchan for anyone to read: "Those credentials are not
    /// a secret … published here on purpose", read-only, TLS required
    /// (comchan.net/observers).
    static let comchan = Broker(host: "mqtt.comchan.net", port: 8883, useTLS: true, username: "mc_uplink", password: "mc_uplink")

    private static var defaults: UserDefaults { .standard }

    static var source: Source {
        Source(rawValue: defaults.string(forKey: sourceKey) ?? "") ?? .comchan
    }

    /// The direct broker for `source`, or nil for the MeshCore MQTT Network
    /// sign-in (which goes through MeshCoreBrokerService) or an incomplete
    /// custom broker.
    static var broker: Broker? {
        switch source {
        case .comchan: return comchan
        case .meshCoreNetwork: return nil
        case .custom:
            let host = (defaults.string(forKey: customHostKey) ?? "").trimmingCharacters(in: .whitespaces)
            guard !host.isEmpty else { return nil }
            let port = defaults.object(forKey: customPortKey) as? Int ?? 8883
            return Broker(
                host: host,
                port: UInt16(clamping: port),
                useTLS: defaults.object(forKey: customTLSKey) as? Bool ?? true,
                username: defaults.string(forKey: customUsernameKey) ?? "",
                password: customPassword
            )
        }
    }

    static var customPassword: String {
        get { SecureKeychain.read(service: keychainService, account: keychainAccount) ?? "" }
        set {
            if newValue.isEmpty {
                _ = SecureKeychain.delete(service: keychainService, account: keychainAccount)
            } else {
                _ = SecureKeychain.write(newValue, service: keychainService, account: keychainAccount)
            }
        }
    }

    /// Region (IATA) codes to read, from "BHM, JAN" style text. Empty means
    /// every region the broker carries.
    static func regions(from text: String) -> [String] {
        var seen = Set<String>()
        return text.uppercased()
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" })
            .map(String.init)
            .filter { $0.count == 3 && $0.allSatisfy(\.isLetter) && seen.insert($0).inserted }
    }

    static var regions: [String] {
        regions(from: defaults.string(forKey: regionsKey) ?? "")
    }

    /// The topic filters to subscribe to for `regions`.
    static func topics(for regions: [String]) -> [String] {
        regions.isEmpty ? ["meshcore/+/+/packets"] : regions.map { "meshcore/\($0)/+/packets" }
    }
}
