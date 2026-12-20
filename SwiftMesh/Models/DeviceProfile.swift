//
//  DeviceProfile.swift
//  SwiftMesh
//
//  A remembered node the user has connected to before (Must: "Multiple node
//  profiles"). `DeviceHub` loads these at launch and offers to reconnect;
//  `DeviceConnection`/`TransportKind` stay the in-memory runtime concept,
//  this is what survives a relaunch.
//

import CryptoKit
import Foundation
import SwiftData

@Model
public final class DeviceProfile {
    @Attribute(.unique) public var id: String
    public var displayName: String
    /// "ble" or "serial".
    public var transportRawValue: String
    /// BLE peripheral UUID string, or the /dev/cu.* path for serial.
    public var transportAddress: String
    public var publicKeyHex: String?
    public var lastConnectedAt: Date
    public var autoConnectOnLaunch: Bool
    public var isFavorite: Bool
    /// Local composer state only. Excluded from exported profile records.
    fileprivate var chatDrafts: Data?

    public init(
        id: String,
        displayName: String,
        transportRawValue: String,
        transportAddress: String,
        publicKeyHex: String? = nil,
        lastConnectedAt: Date = .now,
        autoConnectOnLaunch: Bool = true,
        isFavorite: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.transportRawValue = transportRawValue
        self.transportAddress = transportAddress
        self.publicKeyHex = publicKeyHex
        self.lastConnectedAt = lastConnectedAt
        self.autoConnectOnLaunch = autoConnectOnLaunch
        self.isFavorite = isFavorite
    }
}

/// Separate room and direct conversations, and never restore a channel's
/// unsent text into a different channel assigned to the same slot.
struct ChatDraftAddress: Hashable {
    let profile: String
    let thread: String
    private let key: String

    init(profile: String, thread: String, channelIdentity: String? = nil) {
        self.profile = profile
        self.thread = thread
        let identity = thread + "\0" + (channelIdentity ?? "")
        key = Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
    }

    enum DraftError: Error { case missingProfile, changed(String) }

    @MainActor
    private func read(_ context: ModelContext) throws -> (DeviceProfile, [String: String]) {
        let id = profile
        let request = FetchDescriptor<DeviceProfile>(predicate: #Predicate { $0.id == id })
        guard let radio = try context.fetch(request).first else { throw DraftError.missingProfile }
        guard let data = radio.chatDrafts else { return (radio, [:]) }
        return (radio, try JSONDecoder().decode([String: String].self, from: data))
    }

    @MainActor
    func load(in container: ModelContainer) throws -> String {
        try read(container.mainContext).1[key] ?? ""
    }

    @MainActor
    func save(_ text: String, in container: ModelContainer, replacing expected: String? = nil,
              commit: (ModelContext) throws -> Void = { try $0.save() }) throws {
        // DeviceHub also edits this row. A separate context can leave the
        // main context holding stale data that overwrites the draft on save.
        let context = container.mainContext
        let (radio, existing) = try read(context)
        // Compare and commit on the main actor without a suspension. Swift
        // String equality can hide different UTF-8 wire lengths.
        let current = existing[key] ?? ""
        if current.utf8.elementsEqual(text.utf8) { return }
        if let expected, !current.utf8.elementsEqual(expected.utf8) {
            throw DraftError.changed(current)
        }
        var drafts = existing
        drafts[key] = text.isEmpty ? nil : text
        let previous = radio.chatDrafts
        radio.chatDrafts = drafts.isEmpty ? nil : try JSONEncoder().encode(drafts)
        do {
            try commit(context)
        } catch {
            radio.chatDrafts = previous
            throw error
        }
    }
}

extension ChatDraftAddress {
    /// Resolve draft ownership without returning the saved draft texts.
    static func savedKeys(for profile: DeviceProfile) throws -> Set<String> {
        guard let data = profile.chatDrafts else { return [] }
        return Set(try JSONDecoder().decode([String: String].self, from: data).keys)
    }

    func isSaved(in keys: Set<String>) -> Bool { keys.contains(key) }
}
