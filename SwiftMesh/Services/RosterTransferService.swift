import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import MeshCore

extension UTType {
    static let swiftMeshRoster = UTType(exportedAs: "dev.swiftmesh.roster")
}

struct SwiftMeshRosterDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.swiftMeshRoster, .json]
    var data: Data

    init(data: Data = Data()) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct RosterImportResult {
    let contactCount: Int
    let channelCount: Int
}

/// What an import would do, shown to the user before anything is written.
struct RosterImportPreview {
    let companionName: String
    let newContacts: Int
    let existingContactsSkipped: Int
    let invalidContactsSkipped: Int
    let newChannels: Int
    let existingChannelsSkipped: Int

    var summary: String {
        var parts = ["Roster from \(companionName)."]
        parts.append("Adds \(newContacts) new contact\(newContacts == 1 ? "" : "s") and \(newChannels) new channel\(newChannels == 1 ? "" : "s").")
        let skipped = existingContactsSkipped + existingChannelsSkipped
        if skipped > 0 { parts.append("\(skipped) you already have will be left unchanged.") }
        if invalidContactsSkipped > 0 { parts.append("\(invalidContactsSkipped) malformed entr\(invalidContactsSkipped == 1 ? "y" : "ies") will be ignored.") }
        return parts.joined(separator: " ")
    }
}

/// A roster is a file from someone else, so it is treated as untrusted on
/// import and as shareable on export:
///
/// - Export carries only what another companion needs to recognize contacts
///   and channels. It never includes permission flags (Remote CLI grants),
///   the block list, private notes, or pins. Private channel keys are only
///   included when the user explicitly opts in; hashtag channels always are,
///   since their key is derivable from the name anyway.
/// - Import only ever ADDS contacts and channels the user doesn't already
///   have. It never modifies an existing record, never sets flags or block
///   state, and rejects malformed keys. An earlier version copied flags,
///   block state, notes and channel secrets over existing records, which let
///   a crafted file plant a Remote CLI grant (pushed to the radio on the next
///   Favorite toggle), unblock contacts, or swap a channel's key.
@MainActor
enum RosterTransferService {
    private static let version = 1

    static func makeDocument(for profileID: String, includePrivateChannelKeys: Bool, context: ModelContext) throws -> SwiftMeshRosterDocument {
        let profileDescriptor = FetchDescriptor<DeviceProfile>(predicate: #Predicate { $0.id == profileID })
        guard let profile = try context.fetch(profileDescriptor).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        let contacts = try context.fetch(FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.deviceProfileID == profileID }))
        let channels = try context.fetch(FetchDescriptor<PersistedChannel>(predicate: #Predicate { $0.deviceProfileID == profileID }))
        let exportedChannels = channels.filter { includePrivateChannelKeys || isNameDerived($0) }
        let roster = SwiftMeshRoster(
            version: version,
            createdAt: .now,
            companionName: profile.displayName,
            companionPublicKeyHex: profile.publicKeyHex,
            contacts: contacts.filter { !$0.isBlocked }.map(RosterContact.init),
            channels: exportedChannels.map(RosterChannel.init)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return SwiftMeshRosterDocument(data: try encoder.encode(roster))
    }

    /// Channels with a private (non-name-derived) key, i.e. the ones the
    /// "include private channel keys" export option controls.
    static func privateChannelCount(for profileID: String, context: ModelContext) -> Int {
        let descriptor = FetchDescriptor<PersistedChannel>(predicate: #Predicate { $0.deviceProfileID == profileID })
        return ((try? context.fetch(descriptor)) ?? []).filter { !isNameDerived($0) }.count
    }

    static func preview(_ data: Data, into profileID: String, context: ModelContext) throws -> RosterImportPreview {
        let plan = try plan(data, into: profileID, context: context)
        return RosterImportPreview(
            companionName: plan.companionName,
            newContacts: plan.contactsToAdd.count,
            existingContactsSkipped: plan.existingContacts,
            invalidContactsSkipped: plan.invalidContacts,
            newChannels: plan.channelsToAdd.count,
            existingChannelsSkipped: plan.existingChannels
        )
    }

    static func importRoster(_ data: Data, into profileID: String, context: ModelContext) throws -> RosterImportResult {
        let plan = try plan(data, into: profileID, context: context)
        for (key, item) in plan.contactsToAdd {
            context.insert(PersistedContact(
                id: "\(profileID):\(key)", deviceProfileID: profileID,
                publicKeyHex: key, typeRawValue: item.typeRawValue,
                flagsRawValue: 0, advertisedName: String(item.advertisedName.prefix(64)),
                lastAdvertisement: min(item.lastAdvertisement, .now), lastModified: min(item.lastModified, .now),
                latitude: item.latitude, longitude: item.longitude,
                outPathLength: item.outPathLength, outPathHex: item.outPathHex
            ))
        }
        for (secretHex, item) in plan.channelsToAdd {
            context.insert(PersistedChannel(
                deviceProfileID: profileID, index: item.index, name: String(item.name.prefix(32)),
                secretHex: secretHex, isMuted: false, createdAt: .now
            ))
        }
        try context.save()
        return RosterImportResult(contactCount: plan.contactsToAdd.count, channelCount: plan.channelsToAdd.count)
    }

    private struct ImportPlan {
        let companionName: String
        var contactsToAdd: [(key: String, item: RosterContact)] = []
        var existingContacts = 0
        var invalidContacts = 0
        var channelsToAdd: [(secretHex: String, item: RosterChannel)] = []
        var existingChannels = 0
    }

    private static func plan(_ data: Data, into profileID: String, context: ModelContext) throws -> ImportPlan {
        let roster = try decode(data)
        var plan = ImportPlan(companionName: String(roster.companionName.prefix(64)))

        let contacts = try context.fetch(FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.deviceProfileID == profileID }))
        var knownKeys = Set(contacts.map { $0.publicKeyHex.lowercased() })
        for item in roster.contacts {
            guard let key = normalizedKey(item.publicKeyHex), item.advertisedName.count <= 256 else {
                plan.invalidContacts += 1
                continue
            }
            if knownKeys.contains(key) {
                plan.existingContacts += 1
                continue
            }
            knownKeys.insert(key)
            plan.contactsToAdd.append((key, item))
        }

        let channels = try context.fetch(FetchDescriptor<PersistedChannel>(predicate: #Predicate { $0.deviceProfileID == profileID }))
        var usedIndices = Set(channels.map(\.index))
        for item in roster.channels {
            guard let secret = Data(hexString: item.secretHex), secret.count == 16 else { continue }
            if usedIndices.contains(item.index) {
                plan.existingChannels += 1
                continue
            }
            usedIndices.insert(item.index)
            plan.channelsToAdd.append((secret.hexString, item))
        }
        return plan
    }

    /// A MeshCore public key is exactly 32 bytes. Normalized to lowercase so
    /// a file with uppercase keys can't create a second row for a contact
    /// the device mirror later writes in lowercase.
    private static func normalizedKey(_ raw: String) -> String? {
        guard let data = Data(hexString: raw), data.count == 32 else { return nil }
        return data.hexString.lowercased()
    }

    private static func isNameDerived(_ channel: PersistedChannel) -> Bool {
        guard let secret = Data(hexString: channel.secretHex) else { return false }
        return secret == ChannelSecret.deriveFromName.secretData(channelName: channel.name)
    }

    private static func decode(_ data: Data) throws -> SwiftMeshRoster {
        // A real roster is a few hundred KB at most; refuse anything absurd
        // before handing it to JSONDecoder.
        guard data.count <= 5_000_000 else { throw CocoaError(.fileReadTooLarge) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let roster = try decoder.decode(SwiftMeshRoster.self, from: data)
        guard roster.version == version else { throw CocoaError(.fileReadCorruptFile) }
        return roster
    }
}

private struct SwiftMeshRoster: Codable {
    let version: Int
    let createdAt: Date
    let companionName: String
    let companionPublicKeyHex: String?
    let contacts: [RosterContact]
    let channels: [RosterChannel]
}

/// Older rosters also carried flags, block state, notes, pins and auto-add.
/// Those keys are simply ignored on decode now (Codable skips unknown keys),
/// so old files still import, without the fields that made them dangerous.
private struct RosterContact: Codable {
    let publicKeyHex: String; let typeRawValue: UInt8; let advertisedName: String
    let lastAdvertisement: Date; let lastModified: Date; let latitude: Double; let longitude: Double
    let outPathLength: UInt8; let outPathHex: String
    init(_ value: PersistedContact) {
        publicKeyHex = value.publicKeyHex; typeRawValue = value.typeRawValue; advertisedName = value.advertisedName
        lastAdvertisement = value.lastAdvertisement; lastModified = value.lastModified
        latitude = value.latitude; longitude = value.longitude
        outPathLength = value.outPathLength; outPathHex = value.outPathHex
    }
}

/// Older rosters also carried mute and notification settings; ignored now.
private struct RosterChannel: Codable {
    let index: UInt8; let name: String; let secretHex: String
    init(_ value: PersistedChannel) { index = value.index; name = value.name; secretHex = value.secretHex }
}
