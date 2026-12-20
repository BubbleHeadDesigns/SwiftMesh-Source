//
//  MQTTSettingsStore.swift
//  SwiftMesh
//
//  Settings for the optional MQTT status/telemetry bridge (Settings > MQTT).
//  Broker password lives in the Keychain, never UserDefaults, matching the
//  pattern already used for repeater admin passwords in
//  RepeaterAdminService — kept self-contained here rather than shared,
//  since the two have no other reason to depend on each other.
//

import Foundation
import Security

enum MQTTSettingsStore {
    private static var defaults: UserDefaults { .standard }
    private static let keychainService = "dev.swiftmesh.mqtt"
    private static let keychainAccount = "broker-password"

    static var isEnabled: Bool {
        get { defaults.bool(forKey: "mqttEnabled") }
        set { defaults.set(newValue, forKey: "mqttEnabled") }
    }

    static var host: String {
        get { defaults.string(forKey: "mqttHost") ?? "" }
        set { defaults.set(newValue, forKey: "mqttHost") }
    }

    static var port: Int {
        get {
            let stored = defaults.integer(forKey: "mqttPort")
            return stored == 0 ? 1883 : stored
        }
        set { defaults.set(newValue, forKey: "mqttPort") }
    }

    static var useTLS: Bool {
        get { defaults.bool(forKey: "mqttUseTLS") }
        set { defaults.set(newValue, forKey: "mqttUseTLS") }
    }

    static var username: String {
        get { defaults.string(forKey: "mqttUsername") ?? "" }
        set { defaults.set(newValue, forKey: "mqttUsername") }
    }

    static var topicPrefix: String {
        get {
            let stored = defaults.string(forKey: "mqttTopicPrefix") ?? ""
            return stored.isEmpty ? "swiftmesh" : stored
        }
        set { defaults.set(newValue, forKey: "mqttTopicPrefix") }
    }

    /// Publishes Home Assistant MQTT Discovery config topics alongside the
    /// plain status topics, so devices show up as HA entities automatically
    /// instead of requiring hand-written HA sensor YAML.
    static var homeAssistantDiscovery: Bool {
        get { defaults.object(forKey: "mqttHomeAssistantDiscovery") == nil ? true : defaults.bool(forKey: "mqttHomeAssistantDiscovery") }
        set { defaults.set(newValue, forKey: "mqttHomeAssistantDiscovery") }
    }

    static var password: String {
        get { keychainPassword() ?? "" }
        set {
            if newValue.isEmpty {
                _ = deleteKeychainPassword()
            } else {
                _ = saveKeychainPassword(newValue)
            }
        }
    }

    private static func keychainPassword() -> String? {
        SecureKeychain.read(service: keychainService, account: keychainAccount)
    }

    private static func saveKeychainPassword(_ password: String) -> Bool {
        SecureKeychain.write(password, service: keychainService, account: keychainAccount)
    }

    private static func deleteKeychainPassword() -> Bool {
        SecureKeychain.delete(service: keychainService, account: keychainAccount)
    }
}
