//
//  LocalAPISettingsStore.swift
//  SwiftMesh
//
//  Settings for the optional local REST API (Settings > Local API, macOS
//  only — see LocalAPIServer.swift for why this doesn't extend to iOS). The
//  bearer token lives in the Keychain, matching the pattern already used
//  for the MQTT broker password.
//

#if os(macOS)
import Foundation
import Security

enum LocalAPISettingsStore {
    private static var defaults: UserDefaults { .standard }
    private static let keychainService = "dev.swiftmesh.localapi"
    private static let keychainAccount = "bearer-token"

    static var isEnabled: Bool {
        get { defaults.bool(forKey: "localAPIEnabled") }
        set { defaults.set(newValue, forKey: "localAPIEnabled") }
    }

    static var port: Int {
        get {
            let stored = defaults.integer(forKey: "localAPIPort")
            return (1...65535).contains(stored) ? stored : 8787
        }
        // Clamp here as well as in the UI: `NWEndpoint.Port(rawValue:
        // UInt16(clamping:))` turned a negative or zero entry into port 0,
        // which Network.framework treats as "pick an ephemeral port" — the
        // server then listened somewhere the user could not know about.
        set { defaults.set((1...65535).contains(newValue) ? newValue : 8787, forKey: "localAPIPort") }
    }

    /// `false` (the default) binds the listener to loopback only, so only
    /// processes on this Mac can reach it. `true` binds every interface for
    /// the LAN/Home Assistant use case. The token is the only
    /// authentication and it travels as plaintext HTTP, so the exposed
    /// surface is opt-in rather than the default.
    static var allowLANAccess: Bool {
        get { defaults.bool(forKey: "localAPIAllowLAN") }
        set { defaults.set(newValue, forKey: "localAPIAllowLAN") }
    }

    /// Generated on first use rather than left empty, so "enable the API"
    /// and "the API is unusable with no token" can't happen at the same
    /// time — every caller needs `Authorization: Bearer <token>` from the
    /// moment the server starts accepting connections.
    static var token: String {
        if let cached = tokenCache.value { return cached }
        if let existing = keychainToken(), !existing.isEmpty {
            tokenCache.value = existing
            return existing
        }
        let generated = UUID().uuidString
        _ = saveKeychainToken(generated)
        tokenCache.value = generated
        return generated
    }

    static func regenerateToken() -> String {
        let generated = UUID().uuidString
        _ = saveKeychainToken(generated)
        tokenCache.value = generated
        return generated
    }

    /// The server checks the token on every request, including every
    /// unauthenticated one from anyone who can reach the port. Reading the
    /// Keychain each time put a SecItemCopyMatching on the main actor per
    /// request; the value only changes through regenerateToken().
    private static let tokenCache = LockedValue<String>()

    private static func keychainToken() -> String? {
        SecureKeychain.read(service: keychainService, account: keychainAccount)
    }

    private static func saveKeychainToken(_ token: String) -> Bool {
        SecureKeychain.write(token, service: keychainService, account: keychainAccount)
    }
}
#endif
