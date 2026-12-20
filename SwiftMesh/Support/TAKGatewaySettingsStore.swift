//
//  TAKGatewaySettingsStore.swift
//  SwiftMesh
//
//  Settings for the optional TAK/CoT gateway (Settings > TAK Gateway):
//  relays self/contact positions and MECP emergency reports to ATAK/WinTAK
//  as Cursor-on-Target events. Two transports can be enabled independently
//  (user's choice, not an either/or): UDP broadcast/multicast on the local
//  network, and/or a configured TAK Server. No secrets are stored here (no
//  TAK Server auth beyond optional TLS is supported — see TAKTransport.swift),
//  so unlike MQTTSettingsStore/MeshCoreBrokerSettingsStore this has nothing
//  that needs the Keychain.
//

import Foundation
import Network

enum TAKGatewaySettingsStore {
    /// These fields are plaintext preferences. Accept bare endpoints only.
    static func validHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 254 else { return false }
        if host.contains(":") {
            return !host.contains("%") && IPv6Address(host) != nil
        }
        let name = host.hasSuffix(".") ? host.dropLast() : host[...]
        return !name.isEmpty && name.utf8.count <= 253 &&
            name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
                (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                    label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            }
    }

    private static var defaults: UserDefaults { .standard }

    static var isEnabled: Bool {
        get { defaults.bool(forKey: "takGatewayEnabled") }
        set { defaults.set(newValue, forKey: "takGatewayEnabled") }
    }

    /// On by default (the gateway itself is off by default). On iOS,
    /// multicast and broadcast sends rely on Apple's
    /// `com.apple.developer.networking.multicast` entitlement, granted for
    /// this app and enabled in SwiftMesh-iOS.entitlements.
    static var udpEnabled: Bool {
        get {
            guard defaults.object(forKey: "takGatewayUDPEnabled") != nil else { return udpEnabledByDefault }
            return defaults.bool(forKey: "takGatewayUDPEnabled")
        }
        set { defaults.set(newValue, forKey: "takGatewayUDPEnabled") }
    }

    static let udpEnabledByDefault = true

    /// Defaults to ATAK's own "SA Multicast" group — the address/port ATAK
    /// listens on for local CoT traffic with no server configuration at all.
    static var udpHost: String {
        get {
            let stored = defaults.string(forKey: "takGatewayUDPHost") ?? ""
            return stored.isEmpty ? "239.2.3.1" : stored
        }
        set { defaults.set(newValue, forKey: "takGatewayUDPHost") }
    }

    static var udpPort: Int {
        get {
            let stored = defaults.integer(forKey: "takGatewayUDPPort")
            return stored == 0 ? 6969 : stored
        }
        set { defaults.set(newValue, forKey: "takGatewayUDPPort") }
    }

    static var takServerEnabled: Bool {
        get { defaults.bool(forKey: "takGatewayServerEnabled") }
        set { defaults.set(newValue, forKey: "takGatewayServerEnabled") }
    }

    static var takServerHost: String {
        get { defaults.string(forKey: "takGatewayServerHost") ?? "" }
        set { defaults.set(newValue, forKey: "takGatewayServerHost") }
    }

    static var takServerPort: Int {
        get {
            let stored = defaults.integer(forKey: "takGatewayServerPort")
            return stored == 0 ? 8087 : stored
        }
        set { defaults.set(newValue, forKey: "takGatewayServerPort") }
    }

    static var takServerUseTLS: Bool {
        get { defaults.bool(forKey: "takGatewayServerUseTLS") }
        set { defaults.set(newValue, forKey: "takGatewayServerUseTLS") }
    }

    /// The callsign SwiftMesh's own position report identifies this device
    /// as in TAK — separate from the mesh node's advertised name, since an
    /// operator may want a different callsign convention in TAK.
    static var ownCallsign: String {
        get {
            let stored = defaults.string(forKey: "takGatewayOwnCallsign") ?? ""
            return stored.isEmpty ? "SwiftMesh" : stored
        }
        set { defaults.set(newValue, forKey: "takGatewayOwnCallsign") }
    }

    /// Relay contact/self positions as CoT PLI, on top of MECP alerts.
    /// Off by default: broadcasting every mesh contact's location to a TAK
    /// network is a bigger exposure decision than relaying an emergency
    /// report someone explicitly sent, and shouldn't be silently on just
    /// because the gateway itself got enabled for MECP alerts.
    static var relayPositions: Bool {
        get { defaults.bool(forKey: "takGatewayRelayPositions") }
        set { defaults.set(newValue, forKey: "takGatewayRelayPositions") }
    }
}
