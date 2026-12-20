//
//  PersistedContact.swift
//  SwiftMesh
//
//  Local mirror of a `MeshContact` from the vendored MeshCore package. The
//  package only caches contacts for the lifetime of one `MeshCoreSession`,
//  which cannot survive a reconnect, and it has no concept of a local-only
//  block list, notes, or per-app sort order — so SwiftMesh keeps its own
//  durable copy, upserted from contact events by `ContactSyncService`, with
//  a few fields (`isBlocked`, `notes`, `pinnedAt`) that are local-only and
//  never sent to the device.
//

import Foundation
import SwiftData

@Model
public final class PersistedContact {
    #Index<PersistedContact>([\.deviceProfileID, \.publicKeyHex])
    /// `"<deviceProfileID>:<publicKeyHex>"`, so one node known to two
    /// companions gets two rows. Use `publicKeyHex` for the bare key.
    @Attribute(.unique) public var id: String
    public var deviceProfileID: String
    public var publicKeyHex: String
    public var typeRawValue: UInt8
    public var flagsRawValue: UInt8
    public var advertisedName: String
    public var lastAdvertisement: Date
    public var lastModified: Date
    public var latitude: Double
    public var longitude: Double
    public var outPathLength: UInt8
    public var outPathHex: String

    // Local-only, never synced to the device.
    public var isBlocked: Bool
    public var notes: String
    public var pinnedAt: Date?
    public var autoAddEnabled: Bool
    /// Best SNR seen across this contact's received messages, maintained
    /// incrementally by MessagingCenter as each message arrives. Backs the
    /// Map tab's per-contact quality marker color — was previously
    /// recomputed from scratch by reducing over the ENTIRE message history
    /// on every new message anywhere in the app, which became a multi-
    /// second stall once history grew into the thousands.
    public var bestRecordedSNR: Double?
    /// This contact's most recent `tracePath` result (per-hop SNR, oldest
    /// hop first), persisted so the sparkline in its detail view survives
    /// an app restart instead of resetting to nothing — unlike
    /// DiagnosticsService.traceSignalHistory, which is a deliberately
    /// in-memory rolling buffer (trends compare one path at a time), not a
    /// per-node record. Comma-separated rather than a second SwiftData
    /// table: at most a few dozen hops, never queried or filtered on.
    public var lastTraceHopSNRsCSV: String?
    public var lastTraceAt: Date?
    /// Local-only appearance (see NodeAvatar): an "RRGGBB" color and/or a
    /// photo that replace the node-type color. Never sent anywhere.
    public var avatarColorHex: String?
    @Attribute(.externalStorage) public var avatarImageData: Data?

    public var lastTraceHopSNRs: [Double]? {
        lastTraceHopSNRsCSV?.split(separator: ",").compactMap { Double($0) }
    }

    public init(
        id: String,
        deviceProfileID: String,
        publicKeyHex: String,
        typeRawValue: UInt8,
        flagsRawValue: UInt8,
        advertisedName: String,
        lastAdvertisement: Date,
        lastModified: Date,
        latitude: Double,
        longitude: Double,
        outPathLength: UInt8,
        outPathHex: String,
        isBlocked: Bool = false,
        notes: String = "",
        pinnedAt: Date? = nil,
        autoAddEnabled: Bool = true,
        bestRecordedSNR: Double? = nil
    ) {
        self.id = id
        self.deviceProfileID = deviceProfileID
        self.publicKeyHex = publicKeyHex
        self.typeRawValue = typeRawValue
        self.flagsRawValue = flagsRawValue
        self.advertisedName = advertisedName
        self.lastAdvertisement = lastAdvertisement
        self.lastModified = lastModified
        self.latitude = latitude
        self.longitude = longitude
        self.outPathLength = outPathLength
        self.outPathHex = outPathHex
        self.isBlocked = isBlocked
        self.notes = notes
        self.pinnedAt = pinnedAt
        self.autoAddEnabled = autoAddEnabled
        self.bestRecordedSNR = bestRecordedSNR
    }

    public var isFavorite: Bool { flagsRawValue & 0x01 != 0 }
    public var hasLocation: Bool { latitude != 0 || longitude != 0 }
    public var isFloodPath: Bool { outPathLength == 0xFF }
}

// Explicit identity-based Hashable (needed for SwiftUI Map's `selection:`
// binding, among other things) — @Model does not synthesize this.
extension PersistedContact: Hashable {
    public static func == (lhs: PersistedContact, rhs: PersistedContact) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
