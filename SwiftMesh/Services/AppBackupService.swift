//
//  AppBackupService.swift
//  SwiftMesh
//
//  A versioned, portable backup of SwiftMesh-owned SwiftData records. The
//  node's own identity/private key and firmware settings live on the
//  companion and are not exported. Channel records ARE exported with their
//  shared secret. This service handles the inner JSON, including legacy
//  imports. BackupPasswordSheet seals new exports with BackupEnvelope
//  before the file exporter receives them. Repeater admin
//  passwords are kept in the Keychain and are not included.
//

import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import MeshCore

extension UTType {
    static let swiftMeshBackup = UTType(exportedAs: "dev.swiftmesh.backup")
}

struct SwiftMeshBackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.swiftMeshBackup, .json]

    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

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

@MainActor
enum AppBackupService {
    private static let currentVersion = 8

    /// Avoid materializing the entire SwiftData history alongside the
    /// export records. Unsaved inserts and edits must be included as well.
    private static func records<Model: PersistentModel, Record>(
        _ type: Model.Type, in context: ModelContext, convert: (Model) -> Record
    ) throws -> [Record] {
        var query = FetchDescriptor<Model>()
        if context.hasChanges {
            return try context.fetch(query).map(convert)
        }
        query.includePendingChanges = false
        let batch = 256
        let rows = try context.fetch(query, batchSize: batch)
        var result: [Record] = []
        result.reserveCapacity(rows.count)
        for start in stride(from: 0, to: rows.count, by: batch) {
            autoreleasepool {
                for index in start..<min(start + batch, rows.count) {
                    result.append(convert(rows[index]))
                }
            }
        }
        return result
    }

    static func makeDocument(from context: ModelContext) throws -> SwiftMeshBackupDocument {
        let backup = SwiftMeshBackup(
            version: currentVersion,
            createdAt: .now,
            profiles: try context.fetch(FetchDescriptor<DeviceProfile>()).map(DeviceProfileRecord.init),
            contacts: try records(PersistedContact.self, in: context, convert: ContactRecord.init),
            waypoints: try context.fetch(FetchDescriptor<MapWaypoint>()).map(MapWaypointRecord.init),
            trackPoints: try records(LocationTrackPoint.self, in: context, convert: LocationTrackPointRecord.init),
            heatmapSamples: try records(HeatmapSample.self, in: context, convert: HeatmapSampleRecord.init),
            channels: try context.fetch(FetchDescriptor<PersistedChannel>()).map(ChannelRecord.init),
            messages: try records(PersistedMessage.self, in: context, convert: MessageRecord.init),
            mutedPeers: try context.fetch(FetchDescriptor<MutedPeer>()).map(MutedPeerRecord.init),
            conversationFlags: try context.fetch(FetchDescriptor<ConversationFlag>()).map(ConversationFlagRecord.init),
            mecpIncidents: try context.fetch(FetchDescriptor<MECPIncident>()).map(MECPIncidentRecord.init),
            rxLogEntries: try records(PersistedRxLogEntry.self, in: context, convert: RxLogRecord.init),
            channelSenderFilters: try context.fetch(FetchDescriptor<ChannelSenderFilter>()).map(ChannelSenderFilterRecord.init),
            channelSenderWatches: try context.fetch(FetchDescriptor<ChannelSenderWatch>()).map(ChannelSenderWatchRecord.init),
            contactGroups: try context.fetch(FetchDescriptor<ContactGroup>()).map(ContactGroupRecord.init),
            scheduledMessages: try context.fetch(FetchDescriptor<ScheduledMessage>()).map(ScheduledMessageRecord.init),
            settings: AppSettingsRecord()
        )
        return SwiftMeshBackupDocument(data: try JSONEncoder.swiftMesh.encode(backup))
    }

    static func summary(for data: Data) throws -> String {
        let backup = try decode(data)
        let unknown = backup.messages.lazy.filter {
            $0.isOutgoing && !$0.isDeletedLocally && $0.kindRawValue == MessageKind.channel.rawValue &&
                $0.originalChannelFingerprint == nil
        }.count
        let notice = switch unknown {
        case 0: ""
        case 1: " One outgoing channel message lacks its original key fingerprint and can’t be resent."
        default: " \(unknown) outgoing channel messages lack their original key fingerprints and can’t be resent."
        }
        func count(_ value: Int, _ noun: String) -> String {
            "\(value) \(noun)\(value == 1 ? "" : "s")"
        }
        let items = [
            count(backup.profiles.count, "device"),
            count(backup.contacts.count, "contact"),
            count(backup.waypoints?.count ?? 0, "waypoint"),
            count(backup.trackPoints?.count ?? 0, "track point"),
            count(backup.heatmapSamples?.count ?? 0, "heatmap sample"),
            count(backup.channels.count, "channel")
        ].joined(separator: ", ")
        let messages = count(backup.messages.count, "message")
        let scheduled = count(backup.scheduledMessages?.count ?? 0, "scheduled message")
        return "Backup from \(backup.createdAt.formatted(date: .abbreviated, time: .shortened)): \(items), and \(messages). Restoring replaces the outgoing schedule with \(scheduled). Restored messages must be scheduled again before they can send."
            + notice
    }

    static func restore(_ data: Data, into source: ModelContext) throws {
        let backup = try decode(data)

        if source.hasChanges { try source.save() }
        try withRestoreContext(in: source.container) { context in
            try replaceRecords(with: backup, in: context)
        }
        backup.settings?.apply()
    }

    static func withRestoreContext(in container: ModelContainer, _ changes: (ModelContext) throws -> Void) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        do {
            try changes(context)
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    // Bulk deletes can reach the store immediately. Register each deletion in
    // the restore context so failures before its single save can roll back.
    static func deleteForRestore<Model: PersistentModel>(_ type: Model.Type, in context: ModelContext) throws {
        for record in try context.fetch(FetchDescriptor<Model>()) { context.delete(record) }
    }

    private static func replaceRecords(with backup: SwiftMeshBackup, in context: ModelContext) throws {
        try deleteForRestore(ScheduledMessage.self, in: context)
        try deleteForRestore(PersistedRxLogEntry.self, in: context)
        try deleteForRestore(PersistedMessage.self, in: context)
        try deleteForRestore(MessageReaction.self, in: context)
        try deleteForRestore(PersistedChannel.self, in: context)
        try deleteForRestore(ChannelSenderFilter.self, in: context)
        try deleteForRestore(ChannelSenderWatch.self, in: context)
        try deleteForRestore(MutedPeer.self, in: context)
        try deleteForRestore(ConversationFlag.self, in: context)
        try deleteForRestore(MECPIncident.self, in: context)
        try deleteForRestore(PersistedContact.self, in: context)
        try deleteForRestore(ContactGroup.self, in: context)
        try deleteForRestore(MapWaypoint.self, in: context)
        try deleteForRestore(LocationTrackPoint.self, in: context)
        try deleteForRestore(HeatmapSample.self, in: context)
        try deleteForRestore(DeviceProfile.self, in: context)

        for record in backup.profiles {
            context.insert(DeviceProfile(
                id: record.id,
                displayName: record.displayName,
                transportRawValue: record.transportRawValue,
                transportAddress: record.transportAddress,
                publicKeyHex: record.publicKeyHex,
                lastConnectedAt: record.lastConnectedAt,
                autoConnectOnLaunch: record.autoConnectOnLaunch,
                isFavorite: record.isFavorite
            ))
        }
        for record in backup.scheduledMessages ?? [] {
            let entry = ScheduledMessage(id: record.id, deviceProfileID: record.deviceProfileID,
                                         threadID: record.threadID, text: record.text,
                                         scheduledAt: record.scheduledAt, createdAt: record.createdAt)
            entry.restoredForReview = true
            context.insert(entry)
        }
        for record in backup.contactGroups ?? [] {
            context.insert(ContactGroup(
                id: record.id, deviceProfileID: record.deviceProfileID, name: record.name,
                memberKeys: record.memberKeysStorage.split(separator: ",").map(String.init), createdAt: record.createdAt
            ))
        }
        for record in backup.contacts {
            let contact = PersistedContact(
                id: record.id,
                deviceProfileID: record.deviceProfileID,
                publicKeyHex: record.publicKeyHex,
                typeRawValue: record.typeRawValue,
                flagsRawValue: record.flagsRawValue,
                advertisedName: record.advertisedName,
                lastAdvertisement: record.lastAdvertisement,
                lastModified: record.lastModified,
                latitude: record.latitude,
                longitude: record.longitude,
                outPathLength: record.outPathLength,
                outPathHex: record.outPathHex,
                isBlocked: record.isBlocked,
                notes: record.notes,
                pinnedAt: record.pinnedAt,
                autoAddEnabled: record.autoAddEnabled
            )
            contact.avatarColorHex = record.avatarColorHex
            contact.avatarImageData = record.avatarImageData
            context.insert(contact)
        }
        for record in backup.waypoints ?? [] {
            context.insert(MapWaypoint(
                id: record.id,
                deviceProfileID: record.deviceProfileID,
                name: record.name,
                waypointType: record.waypointType,
                latitude: record.latitude,
                longitude: record.longitude,
                createdAt: record.createdAt
            ))
        }
        for record in backup.trackPoints ?? [] {
            context.insert(LocationTrackPoint(id: record.id, deviceProfileID: record.deviceProfileID, latitude: record.latitude, longitude: record.longitude, recordedAt: record.recordedAt))
        }
        for record in backup.heatmapSamples ?? [] {
            context.insert(HeatmapSample(id: record.id, deviceProfileID: record.deviceProfileID, latitude: record.latitude, longitude: record.longitude, snr: record.snr, rssi: record.rssi, recordedAt: record.recordedAt))
        }
        for record in backup.channels {
            let channel = PersistedChannel(
                deviceProfileID: record.deviceProfileID,
                index: record.index,
                name: record.name,
                secretHex: record.secretHex,
                isMuted: record.isMuted,
                createdAt: record.createdAt
            )
            channel.notificationLevelRawValue = record.notificationLevelRawValue
            context.insert(channel)
        }
        for record in backup.messages {
            let reactions = record.reactions.map { MessageReaction(emoji: $0.emoji, addedAt: $0.addedAt) }
            let message = PersistedMessage(
                id: record.id,
                deviceProfileID: record.deviceProfileID,
                kind: MessageKind(rawValue: record.kindRawValue) ?? .direct,
                peerPublicKeyHex: record.peerPublicKeyHex,
                channelIndex: record.channelIndex,
                senderPublicKeyPrefixHex: record.senderPublicKeyPrefixHex,
                roomAuthorPrefixHex: record.roomAuthorPrefixHex,
                text: record.text,
                textTypeRawValue: record.textTypeRawValue,
                senderTimestamp: record.senderTimestamp,
                receivedAt: record.receivedAt,
                isOutgoing: record.isOutgoing,
                deliveryStatus: DeliveryStatus(rawValue: record.deliveryStatusRawValue) ?? .notApplicable,
                expectedAckHex: record.expectedAckHex,
                snr: record.snr,
                rssi: record.rssi,
                pathLength: record.pathLength,
                pathHopsHex: record.pathHopsHex,
                heardRepeats: record.heardRepeats,
                observedRepeaterNames: record.observedRepeaterNamesStorage?.split(separator: "\n").map(String.init) ?? [],
                retryCount: record.retryCount,
                isRead: record.isRead,
                isDeletedLocally: record.isDeletedLocally,
                isBookmarked: record.isBookmarked ?? false,
                isMention: record.isMention ?? false,
                imageData: record.imageData.flatMap { Data(base64Encoded: $0) },
                imageTransferID: record.imageTransferID,
                reactions: reactions
            )
            message.isKeywordFiltered = record.isKeywordFiltered ?? false
            message.channelFingerprint = record.originalChannelFingerprint
            message.observedRepeaterPublicKeysStorage = record.observedRepeaterPublicKeysStorage ?? ""
            message.linkPreviewTitle = record.linkPreviewTitle
            message.linkPreviewURL = record.linkPreviewURL
            message.linkPreviewImageURL = record.linkPreviewImageURL
            context.insert(message)
        }
        for record in backup.mutedPeers {
            let peer = MutedPeer(
                deviceProfileID: record.deviceProfileID,
                peerPublicKeyHex: record.peerPublicKeyHex,
                mutedAt: record.mutedAt
            )
            peer.notificationLevelRawValue = record.notificationLevelRawValue
            context.insert(peer)
        }
        for record in backup.conversationFlags ?? [] {
            context.insert(ConversationFlag(
                deviceProfileID: record.deviceProfileID,
                threadID: record.threadID,
                isPinned: record.isPinned,
                isArchived: record.isArchived,
                pinnedAt: record.pinnedAt
            ))
        }
        for record in backup.mecpIncidents ?? [] {
            let incident = MECPIncident(
                id: record.id, deviceProfileID: record.deviceProfileID, threadID: record.threadID,
                senderKey: record.senderKey, senderDisplayName: record.senderDisplayName,
                severityRawValue: record.severityRawValue, codesText: record.codesText, freetext: record.freetext,
                firstHeardAt: record.firstHeardAt, lastHeardAt: record.lastHeardAt,
                isResolved: record.isResolved, ackSentAt: record.ackSentAt
            )
            incident.ackCount = record.ackCount ?? 0
            context.insert(incident)
        }
        for record in backup.rxLogEntries {
            context.insert(PersistedRxLogEntry(
                id: record.id,
                deviceProfileID: record.deviceProfileID,
                receivedAt: record.receivedAt,
                payloadTypeRawValue: record.payloadTypeRawValue,
                pathLengthRawValue: record.pathLengthRawValue,
                pathNodesHex: record.pathNodesHex,
                snr: record.snr,
                rssi: record.rssi,
                senderPublicKeyPrefixHex: record.senderPublicKeyPrefixHex,
                packetHash: record.packetHash
            ))
        }
        for record in backup.channelSenderFilters ?? [] {
            context.insert(ChannelSenderFilter(
                deviceProfileID: record.deviceProfileID,
                channelIndex: record.channelIndex,
                displayName: record.displayName,
                normalizedName: record.normalizedName
            ))
        }
        for record in backup.channelSenderWatches ?? [] {
            context.insert(ChannelSenderWatch(
                deviceProfileID: record.deviceProfileID,
                displayName: record.displayName,
                normalizedName: record.normalizedName
            ))
        }

    }

    private static func decode(_ data: Data) throws -> SwiftMeshBackup {
        let backup = try JSONDecoder.swiftMesh.decode(SwiftMeshBackup.self, from: data)
        guard (1...currentVersion).contains(backup.version) else {
            throw BackupError.unsupportedVersion(backup.version)
        }
        return backup
    }
}

private enum BackupError: LocalizedError {
    case unsupportedVersion(Int)

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version): "This backup uses unsupported format version \(version)."
        }
    }
}

private struct SwiftMeshBackup: Codable {
    let version: Int
    let createdAt: Date
    let profiles: [DeviceProfileRecord]
    let contacts: [ContactRecord]
    let waypoints: [MapWaypointRecord]?
    let trackPoints: [LocationTrackPointRecord]?
    let heatmapSamples: [HeatmapSampleRecord]?
    let channels: [ChannelRecord]
    let messages: [MessageRecord]
    let mutedPeers: [MutedPeerRecord]
    let conversationFlags: [ConversationFlagRecord]?
    let mecpIncidents: [MECPIncidentRecord]?
    let rxLogEntries: [RxLogRecord]
    let channelSenderFilters: [ChannelSenderFilterRecord]?
    let channelSenderWatches: [ChannelSenderWatchRecord]?
    /// Version 7+.
    let contactGroups: [ContactGroupRecord]?
    let scheduledMessages: [ScheduledMessageRecord]?
    /// Optional to keep version-one exports restorable. Those files predate
    /// backup of `@AppStorage` preferences and intentionally leave them alone.
    let settings: AppSettingsRecord?
}

private struct ScheduledMessageRecord: Codable {
    let id: UUID
    let deviceProfileID: String
    let threadID: String
    let text: String
    let scheduledAt: Date
    let createdAt: Date

    init(_ message: ScheduledMessage) {
        id = message.id
        deviceProfileID = message.deviceProfileID
        threadID = message.threadID
        text = message.text
        scheduledAt = message.scheduledAt
        createdAt = message.createdAt
    }
}

private struct AppSettingsRecord: Codable {
    let colorSchemeOverride: String
    let accentColorName: String
    let hapticsEnabled: Bool
    let notificationsEnabled: Bool
    let showPathUnderMessages: Bool
    let widgetsEnabled: Bool
    let liveActivitiesEnabled: Bool
    let dynamicIslandEnabled: Bool
    let meshLogMaxSizeMB: Int
    let siriAnalysisEnabled: Bool
    /// Version 7+: Settings › Appearance › Node Colors, by storage key.
    let nodeTypeColors: [String: String]?
    /// Version 7+: Dashboard Background style and colors (not the photo).
    let dashboardBackground: [String: String]?

    init(defaults: UserDefaults = .standard) {
        colorSchemeOverride = defaults.string(forKey: "colorSchemeOverride") ?? AppColorScheme.system.rawValue
        accentColorName = defaults.string(forKey: AppAccent.storageKey) ?? AppAccent.defaultName
        hapticsEnabled = defaults.object(forKey: "hapticsEnabled") as? Bool ?? true
        notificationsEnabled = defaults.object(forKey: "notificationsEnabled") as? Bool ?? true
        showPathUnderMessages = defaults.object(forKey: "showPathUnderMessages") as? Bool ?? false
        widgetsEnabled = WidgetSnapshotStore.isWidgetEnabled
        liveActivitiesEnabled = WidgetSnapshotStore.isLiveActivityEnabled
        dynamicIslandEnabled = WidgetSnapshotStore.isDynamicIslandEnabled
        meshLogMaxSizeMB = defaults.object(forKey: MeshLogStorage.maxFileSizeMBKey) as? Int ?? MeshLogStorage.defaultMaxFileSizeMB
        siriAnalysisEnabled = defaults.object(forKey: MeshLogStorage.siriAnalysisEnabledKey) as? Bool ?? false
        var colors: [String: String] = [:]
        for type in [ContactType.chat, .repeater, .room] {
            let key = NodeTypeColors.storageKey(for: type)
            if let hex = defaults.string(forKey: key) { colors[key] = hex }
        }
        nodeTypeColors = colors
        var background: [String: String] = [:]
        for key in [DashboardBackgroundSettings.styleKey, DashboardBackgroundSettings.primaryColorKey, DashboardBackgroundSettings.secondaryColorKey] {
            if let value = defaults.string(forKey: key) { background[key] = value }
        }
        dashboardBackground = background
    }

    func apply(defaults: UserDefaults = .standard) {
        defaults.set(colorSchemeOverride, forKey: "colorSchemeOverride")
        defaults.set(accentColorName, forKey: "accentColorName")
        defaults.set(hapticsEnabled, forKey: "hapticsEnabled")
        defaults.set(notificationsEnabled, forKey: "notificationsEnabled")
        defaults.set(showPathUnderMessages, forKey: "showPathUnderMessages")
        defaults.set(meshLogMaxSizeMB, forKey: MeshLogStorage.maxFileSizeMBKey)
        defaults.set(siriAnalysisEnabled, forKey: MeshLogStorage.siriAnalysisEnabledKey)
        if let dashboardBackground {
            for key in [DashboardBackgroundSettings.styleKey, DashboardBackgroundSettings.primaryColorKey, DashboardBackgroundSettings.secondaryColorKey] {
                defaults.set(dashboardBackground[key], forKey: key)
            }
        }
        if let nodeTypeColors {
            for type in [ContactType.chat, .repeater, .room] {
                let key = NodeTypeColors.storageKey(for: type)
                defaults.set(nodeTypeColors[key], forKey: key)
            }
        }
        WidgetSnapshotStore.setFeatureEnabled(widgetsEnabled, forKey: WidgetSnapshotStore.widgetsEnabledKey)
        WidgetSnapshotStore.setFeatureEnabled(liveActivitiesEnabled, forKey: WidgetSnapshotStore.liveActivitiesEnabledKey)
        WidgetSnapshotStore.setFeatureEnabled(dynamicIslandEnabled, forKey: WidgetSnapshotStore.dynamicIslandEnabledKey)
    }
}

private struct DeviceProfileRecord: Codable {
    let id: String; let displayName: String; let transportRawValue: String; let transportAddress: String
    let publicKeyHex: String?; let lastConnectedAt: Date; let autoConnectOnLaunch: Bool; let isFavorite: Bool
    init(_ value: DeviceProfile) { id = value.id; displayName = value.displayName; transportRawValue = value.transportRawValue; transportAddress = value.transportAddress; publicKeyHex = value.publicKeyHex; lastConnectedAt = value.lastConnectedAt; autoConnectOnLaunch = value.autoConnectOnLaunch; isFavorite = value.isFavorite }
}

private struct ContactRecord: Codable {
    let id: String; let deviceProfileID: String; let publicKeyHex: String; let typeRawValue: UInt8; let flagsRawValue: UInt8
    let advertisedName: String; let lastAdvertisement: Date; let lastModified: Date; let latitude: Double; let longitude: Double
    let outPathLength: UInt8; let outPathHex: String; let isBlocked: Bool; let notes: String; let pinnedAt: Date?; let autoAddEnabled: Bool
    /// Version 7+; absent (nil) in older backups.
    let avatarColorHex: String?; let avatarImageData: Data?
    init(_ value: PersistedContact) { avatarColorHex = value.avatarColorHex; avatarImageData = value.avatarImageData; id = value.id; deviceProfileID = value.deviceProfileID; publicKeyHex = value.publicKeyHex; typeRawValue = value.typeRawValue; flagsRawValue = value.flagsRawValue; advertisedName = value.advertisedName; lastAdvertisement = value.lastAdvertisement; lastModified = value.lastModified; latitude = value.latitude; longitude = value.longitude; outPathLength = value.outPathLength; outPathHex = value.outPathHex; isBlocked = value.isBlocked; notes = value.notes; pinnedAt = value.pinnedAt; autoAddEnabled = value.autoAddEnabled }
}

private struct ContactGroupRecord: Codable {
    let id: UUID; let deviceProfileID: String; let name: String; let memberKeysStorage: String; let createdAt: Date
    init(_ value: ContactGroup) { id = value.id; deviceProfileID = value.deviceProfileID; name = value.name; memberKeysStorage = value.memberKeysStorage; createdAt = value.createdAt }
}

private struct MapWaypointRecord: Codable {
    let id: UUID; let deviceProfileID: String; let name: String; let waypointType: String
    let latitude: Double; let longitude: Double; let createdAt: Date
    init(_ value: MapWaypoint) { id = value.id; deviceProfileID = value.deviceProfileID; name = value.name; waypointType = value.waypointType; latitude = value.latitude; longitude = value.longitude; createdAt = value.createdAt }
}

private struct LocationTrackPointRecord: Codable {
    let id: UUID; let deviceProfileID: String; let latitude: Double; let longitude: Double; let recordedAt: Date
    init(_ value: LocationTrackPoint) { id = value.id; deviceProfileID = value.deviceProfileID; latitude = value.latitude; longitude = value.longitude; recordedAt = value.recordedAt }
}

private struct HeatmapSampleRecord: Codable {
    let id: UUID; let deviceProfileID: String; let latitude: Double; let longitude: Double; let snr: Double; let rssi: Int?; let recordedAt: Date
    init(_ value: HeatmapSample) { id = value.id; deviceProfileID = value.deviceProfileID; latitude = value.latitude; longitude = value.longitude; snr = value.snr; rssi = value.rssi; recordedAt = value.recordedAt }
}

private struct ChannelRecord: Codable {
    let deviceProfileID: String; let index: UInt8; let name: String; let secretHex: String; let isMuted: Bool; let notificationLevelRawValue: String; let createdAt: Date
    init(_ value: PersistedChannel) { deviceProfileID = value.deviceProfileID; index = value.index; name = value.name; secretHex = value.secretHex; isMuted = value.isMuted; notificationLevelRawValue = value.notificationLevelRawValue; createdAt = value.createdAt }
}

private struct ChannelSenderFilterRecord: Codable {
    let deviceProfileID: String; let channelIndex: UInt8; let displayName: String; let normalizedName: String
    init(_ value: ChannelSenderFilter) { deviceProfileID = value.deviceProfileID; channelIndex = value.channelIndex; displayName = value.displayName; normalizedName = value.normalizedName }
}

private struct ChannelSenderWatchRecord: Codable {
    let deviceProfileID: String; let displayName: String; let normalizedName: String
    init(_ value: ChannelSenderWatch) { deviceProfileID = value.deviceProfileID; displayName = value.displayName; normalizedName = value.normalizedName }
}

private struct MessageReactionRecord: Codable { let emoji: String; let addedAt: Date; init(_ value: MessageReaction) { emoji = value.emoji; addedAt = value.addedAt } }

private struct MessageRecord: Codable {
    // Optional for older archives. Never infer the past audience from a
    // channel record exported later, after the slot may have changed.
    let channelFingerprint: String?
    // Older backups predate these per-message visibility and alert flags.
    let isMention: Bool?
    let isKeywordFiltered: Bool?

    var originalChannelFingerprint: Data? {
        guard isOutgoing, kindRawValue == MessageKind.channel.rawValue, channelIndex != nil,
              let channelFingerprint, channelFingerprint.utf8.count == 44,
              let digest = Data(base64Encoded: channelFingerprint), digest.count == 32 else { return nil }
        return digest
    }

    let id: UUID; let deviceProfileID: String; let kindRawValue: String; let peerPublicKeyHex: String?; let channelIndex: UInt8?; let senderPublicKeyPrefixHex: String?
    let roomAuthorPrefixHex: String?
    let text: String; let textTypeRawValue: UInt8; let senderTimestamp: Date; let receivedAt: Date; let isOutgoing: Bool
    let deliveryStatusRawValue: String; let expectedAckHex: String?; let snr: Double?; let rssi: Int?; let pathLength: UInt8?; let pathHopsHex: String?
    let heardRepeats: Int; let observedRepeaterNamesStorage: String?; let observedRepeaterPublicKeysStorage: String?; let retryCount: Int; let isRead: Bool; let isDeletedLocally: Bool; let isBookmarked: Bool?; let imageData: String?; let imageTransferID: UUID?
    let linkPreviewTitle: String?; let linkPreviewURL: String?; let linkPreviewImageURL: String?; let reactions: [MessageReactionRecord]
    init(_ value: PersistedMessage) {
        isMention = value.isMention
        isKeywordFiltered = value.isKeywordFiltered
        if value.isOutgoing, value.kind == .channel, value.channelIndex != nil,
           let digest = value.channelFingerprint, digest.count == 32 {
            channelFingerprint = digest.base64EncodedString()
        } else {
            channelFingerprint = nil
        }
        id = value.id; deviceProfileID = value.deviceProfileID; kindRawValue = value.kindRawValue; peerPublicKeyHex = value.peerPublicKeyHex; channelIndex = value.channelIndex; senderPublicKeyPrefixHex = value.senderPublicKeyPrefixHex; roomAuthorPrefixHex = value.roomAuthorPrefixHex; text = value.text; textTypeRawValue = value.textTypeRawValue; senderTimestamp = value.senderTimestamp; receivedAt = value.receivedAt; isOutgoing = value.isOutgoing; deliveryStatusRawValue = value.deliveryStatusRawValue; expectedAckHex = value.expectedAckHex; snr = value.snr; rssi = value.rssi; pathLength = value.pathLength; pathHopsHex = value.pathHopsHex; heardRepeats = value.heardRepeats; observedRepeaterNamesStorage = value.observedRepeaterNamesStorage; observedRepeaterPublicKeysStorage = value.observedRepeaterPublicKeysStorage; retryCount = value.retryCount; isRead = value.isRead; isDeletedLocally = value.isDeletedLocally; isBookmarked = value.isBookmarked; imageData = value.imageData?.base64EncodedString(); imageTransferID = value.imageTransferID; linkPreviewTitle = value.linkPreviewTitle; linkPreviewURL = value.linkPreviewURL; linkPreviewImageURL = value.linkPreviewImageURL; reactions = value.reactions.map(MessageReactionRecord.init) }
}

private struct MutedPeerRecord: Codable { let deviceProfileID: String; let peerPublicKeyHex: String; let mutedAt: Date; let notificationLevelRawValue: String; init(_ value: MutedPeer) { deviceProfileID = value.deviceProfileID; peerPublicKeyHex = value.peerPublicKeyHex; mutedAt = value.mutedAt; notificationLevelRawValue = value.notificationLevelRawValue } }

private struct ConversationFlagRecord: Codable { let deviceProfileID: String; let threadID: String; let isPinned: Bool; let isArchived: Bool; let pinnedAt: Date?; init(_ value: ConversationFlag) { deviceProfileID = value.deviceProfileID; threadID = value.threadID; isPinned = value.isPinned; isArchived = value.isArchived; pinnedAt = value.pinnedAt } }

private struct MECPIncidentRecord: Codable {
    let id: String; let deviceProfileID: String; let threadID: String; let senderKey: String; let senderDisplayName: String
    let severityRawValue: Int; let codesText: String; let freetext: String
    let firstHeardAt: Date; let lastHeardAt: Date; let isResolved: Bool; let ackSentAt: Date?
    /// Optional so version-6 backups written before ack counting decode.
    let ackCount: Int?
    init(_ value: MECPIncident) {
        id = value.id; deviceProfileID = value.deviceProfileID; threadID = value.threadID
        senderKey = value.senderKey; senderDisplayName = value.senderDisplayName
        severityRawValue = value.severityRawValue; codesText = value.codesText; freetext = value.freetext
        firstHeardAt = value.firstHeardAt; lastHeardAt = value.lastHeardAt
        isResolved = value.isResolved; ackSentAt = value.ackSentAt; ackCount = value.ackCount
    }
}

private struct RxLogRecord: Codable {
    let id: UUID; let deviceProfileID: String; let receivedAt: Date; let payloadTypeRawValue: UInt8; let pathLengthRawValue: UInt8; let pathNodesHex: String; let snr: Double?; let rssi: Int?; let senderPublicKeyPrefixHex: String?; let packetHash: String
    init(_ value: PersistedRxLogEntry) { id = value.id; deviceProfileID = value.deviceProfileID; receivedAt = value.receivedAt; payloadTypeRawValue = value.payloadTypeRawValue; pathLengthRawValue = value.pathLengthRawValue; pathNodesHex = value.pathNodesHex; snr = value.snr; rssi = value.rssi; senderPublicKeyPrefixHex = value.senderPublicKeyPrefixHex; packetHash = value.packetHash }
}

private extension JSONEncoder {
    static let swiftMesh: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
}

private extension JSONDecoder {
    static let swiftMesh: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
