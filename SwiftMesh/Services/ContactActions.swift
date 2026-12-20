//
//  ContactActions.swift
//  SwiftMesh
//
//  Device-side contact changes shared by the contact list, its context menu,
//  Find Stale Contacts, and the contact detail screen. Each returns a
//  user-facing error message, or nil on success.
//

import Foundation
import SwiftData
import MeshCore

@MainActor
enum ContactActions {
    /// Writes `flags` to the local mirror, then to the device.
    static func setFlags(
        _ flags: ContactFlags,
        for contact: PersistedContact,
        session: MeshCoreSession?,
        modelContext: ModelContext
    ) async -> String? {
        contact.flagsRawValue = flags.rawValue
        try? modelContext.save()
        guard let session, let key = Data(hexString: contact.publicKeyHex) else {
            return "Not connected — the change is saved locally but wasn't sent to the device."
        }
        do {
            guard let meshContact = try await session.getContact(publicKey: key) else {
                return "Device no longer knows this contact."
            }
            try await session.changeContactFlags(meshContact, flags: flags)
            // Keep what the node actually stored, not what was sent.
            if let stored = try? await session.getContact(publicKey: key) {
                contact.flagsRawValue = stored.flags.rawValue
                try? modelContext.save()
                if stored.flags != flags {
                    return "The node kept different settings for this contact."
                }
            }
            return nil
        } catch {
            return "Couldn't update the device: \(error.userMessage)"
        }
    }

    /// Keeping a contact sets the firmware's favourite flag. "Overwrite
    /// Oldest When Full" only ever replaces non-favourite contacts, so a kept
    /// contact survives the node's contact-list cleanup.
    static func setKept(
        _ kept: Bool,
        for contact: PersistedContact,
        session: MeshCoreSession?,
        modelContext: ModelContext
    ) async -> String? {
        var flags = ContactFlags(rawValue: contact.flagsRawValue)
        if kept { flags.insert(.favorite) } else { flags.remove(.favorite) }
        return await setFlags(flags, for: contact, session: session, modelContext: modelContext)
    }

    /// Removes the contact from the device, then from the local mirror.
    static func remove(
        _ contact: PersistedContact,
        session: MeshCoreSession?,
        modelContext: ModelContext
    ) async -> String? {
        guard let session, let key = Data(hexString: contact.publicKeyHex) else {
            return "Not connected — can't remove the contact from the device."
        }
        do {
            try await session.removeContact(publicKey: key)
            RouteHistory.shared.clear(profile: contact.deviceProfileID, contact: key)
            modelContext.delete(contact)
            try? modelContext.save()
            return nil
        } catch {
            return "Couldn't remove the contact: \(error.userMessage)"
        }
    }
}
