//
//  SecureKeychain.swift
//  SwiftMesh
//
//  One place for every secret SwiftMesh keeps (MQTT broker password,
//  MeshCore broker token, Local API bearer token, repeater/room admin
//  passwords), so they all get the same protection:
//
//  - `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`: never included in
//    device backups or migrated to a new device, and readable in the
//    background after first unlock (the MQTT bridge needs that). The old
//    per-store code set no accessibility class, so items defaulted to
//    `WhenUnlocked` and travelled in encrypted backups.
//  - On macOS, the data-protection keychain (`kSecUseDataProtectionKeychain`)
//    rather than the legacy file-based login keychain.
//  - Never synchronizable (no iCloud Keychain).
//
//  Existing items are migrated transparently on first read: an item found
//  only in the legacy keychain, or with the old accessibility class, is
//  rewritten with the attributes above and the old copy removed, so nobody
//  loses a saved password when this lands.
//

import Foundation
import Security

enum SecureKeychain {
    private static var protectionAttributes: [String: Any] {
        var attributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false
        ]
        #if os(macOS)
        attributes[kSecUseDataProtectionKeychain as String] = true
        #endif
        return attributes
    }

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    static func read(service: String, account: String) -> String? {
        var current = baseQuery(service: service, account: account)
        #if os(macOS)
        current[kSecUseDataProtectionKeychain as String] = true
        #endif
        current[kSecReturnData as String] = true
        current[kSecReturnAttributes as String] = true
        current[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: AnyObject?
        if SecItemCopyMatching(current as CFDictionary, &item) == errSecSuccess,
           let attributes = item as? [String: Any],
           let data = attributes[kSecValueData as String] as? Data,
           let value = String(data: data, encoding: .utf8) {
            let accessible = attributes[kSecAttrAccessible as String] as? String
            if accessible != (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String) {
                write(value, service: service, account: account)
            }
            return value
        }

        #if os(macOS)
        // Not in the data-protection keychain: look for a copy written by
        // an earlier build in the legacy file keychain, and move it.
        var legacy = baseQuery(service: service, account: account)
        legacy[kSecReturnData as String] = true
        legacy[kSecMatchLimit as String] = kSecMatchLimitOne
        var legacyItem: AnyObject?
        if SecItemCopyMatching(legacy as CFDictionary, &legacyItem) == errSecSuccess,
           let data = legacyItem as? Data,
           let value = String(data: data, encoding: .utf8) {
            if write(value, service: service, account: account) {
                SecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
            }
            return value
        }
        #endif
        return nil
    }

    /// Updates the existing item in place (including its accessibility class,
    /// which SecItemUpdate can change) or adds it. Never delete-then-add: a
    /// failed add after the delete would lose the secret.
    @discardableResult
    static func write(_ value: String, service: String, account: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        var query = baseQuery(service: service, account: account)
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var item = baseQuery(service: service, account: account).merging(protectionAttributes) { _, new in new }
        item[kSecValueData as String] = data
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    /// Removes the item from both the current and (on macOS) legacy keychain.
    @discardableResult
    static func delete(service: String, account: String) -> Bool {
        let removedCurrent = deleteCurrent(service: service, account: account)
        #if os(macOS)
        let removedLegacy = SecItemDelete(baseQuery(service: service, account: account) as CFDictionary) == errSecSuccess
        return removedCurrent || removedLegacy
        #else
        return removedCurrent
        #endif
    }

    @discardableResult
    private static func deleteCurrent(service: String, account: String) -> Bool {
        var query = baseQuery(service: service, account: account)
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return SecItemDelete(query as CFDictionary) == errSecSuccess
    }
}
