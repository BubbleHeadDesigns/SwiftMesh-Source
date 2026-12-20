//
//  PersistedRxLogEntry.swift
//  SwiftMesh
//
//  Durable counterpart to MessagingCenter's old in-memory RX-log window.
//  Confirmed against MeshCore One's own source (SyncCoordinator+
//  MessageHandlers.swift, lookupRxLogEntry): they persist RX log entries
//  to their local database and correlate a message's real per-hop path
//  against that store, rather than holding a small live buffer — that's
//  why their path data survives a reconnect (and, per the user, even an
//  app relaunch — as long as the RX log push for that specific packet
//  arrived at all; see MessagingCenter.correlatePath's own header for the
//  hard limit that remains regardless: a packet fully missed while
//  disconnected never had an RX log push to persist in the first place).
//
//  Scoped narrowly to what path correlation actually needs — only
//  .textMessage/.groupText entries are ever written (see
//  DiagnosticsService/MessagingCenter's write path), not a general
//  packet-log archive. Consumed entries are deleted immediately on match;
//  unconsumed ones are pruned after a short retention window so a busy,
//  chatty channel doesn't grow this table unbounded.
//

import Foundation
import SwiftData

@Model
public final class PersistedRxLogEntry {
    // correlatePath runs this lookup for every incoming message.
    #Index<PersistedRxLogEntry>([\.deviceProfileID, \.payloadTypeRawValue, \.pathLengthRawValue, \.receivedAt])
    @Attribute(.unique) public var id: UUID
    public var deviceProfileID: String
    public var receivedAt: Date
    /// Raw `PayloadType.rawValue` — only ever `.textMessage` (2) or
    /// `.groupText` (5) in practice, but stored raw to avoid a package
    /// dependency in this file.
    public var payloadTypeRawValue: UInt8
    public var pathLengthRawValue: UInt8
    /// Raw path-node bytes, hex-encoded, exactly as `ParsedRxLogData
    /// .pathNodes` reported them — undecoded (hop-hash-size grouping
    /// happens at read time via `decodePathLen`, same as everywhere else
    /// this app handles a path).
    public var pathNodesHex: String
    public var snr: Double?
    public var rssi: Int?
    public var senderPublicKeyPrefixHex: String?
    /// `ParsedRxLogData.packetHash` — SHA256 of the packet payload AFTER
    /// path-byte extraction (per the package's own doc comment on it), so
    /// it stays identical across every hop's retransmission of the same
    /// logical packet even though the path field itself grows each hop.
    /// That's exactly what makes it usable for "heard repeats" detection:
    /// grouping stored entries by this value counts how many separate
    /// times this device heard the *same* packet relayed, not how many
    /// different packets it received.
    public var packetHash: String = ""

    public init(
        id: UUID = UUID(),
        deviceProfileID: String,
        receivedAt: Date = .now,
        payloadTypeRawValue: UInt8,
        pathLengthRawValue: UInt8,
        pathNodesHex: String,
        snr: Double?,
        rssi: Int?,
        senderPublicKeyPrefixHex: String?,
        packetHash: String
    ) {
        self.id = id
        self.deviceProfileID = deviceProfileID
        self.receivedAt = receivedAt
        self.payloadTypeRawValue = payloadTypeRawValue
        self.pathLengthRawValue = pathLengthRawValue
        self.pathNodesHex = pathNodesHex
        self.snr = snr
        self.rssi = rssi
        self.senderPublicKeyPrefixHex = senderPublicKeyPrefixHex
        self.packetHash = packetHash
    }
}

extension PersistedRxLogEntry {
    /// Only temporary path-correlation rows are eligible. Keep pending
    /// inserts and unrelated user edits in the caller's context untouched.
    @MainActor
    static func prune(in context: ModelContext, profileID: String, before cutoff: Date) throws {
        let maintenance = ModelContext(context.container)
        let expired = #Predicate<PersistedRxLogEntry> {
            $0.deviceProfileID == profileID && $0.receivedAt < cutoff
        }
        var probe = FetchDescriptor<PersistedRxLogEntry>(predicate: expired)
        probe.fetchLimit = 1
        guard try !maintenance.fetchIdentifiers(probe).isEmpty else { return }
        try maintenance.delete(model: PersistedRxLogEntry.self, where: expired)
        try maintenance.save()
    }
}
