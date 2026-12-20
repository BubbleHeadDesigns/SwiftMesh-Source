//
//  MECPIncident.swift
//  SwiftMesh
//
//  One tracked MECP report (see MECPReport), upserted by MessagingCenter
//  as reports are heard. Keyed by sender + threadID rather than per-message,
//  so a resend of the same report while its emergency outbox retries (or a
//  second client's copy heard twice) doesn't create duplicate rows —
//  mirrors mesh-client's "the same report heard on several protocols
//  appears once."
//

import Foundation
import SwiftData

@Model
public final class MECPIncident {
    @Attribute(.unique) public var id: String  // "<deviceProfileID>:<threadID>:<senderKey>:<severity>:<codes>"
    public var deviceProfileID: String
    public var threadID: String
    /// Hex public key of the sender when known (direct/room), or the
    /// channel's own sender-prefix hex for a channel report — whatever
    /// identity MessagingCenter already resolved for the carrying message.
    public var senderKey: String
    public var senderDisplayName: String
    public var severityRawValue: Int
    public var codesText: String
    public var freetext: String
    public var firstHeardAt: Date
    public var lastHeardAt: Date
    public var isResolved: Bool
    public var ackSentAt: Date?
    /// Acknowledgements (`R01` echoing this report's codes) overheard on
    /// the same thread. Heard-by-network, not a read receipt: it means the
    /// mesh carried the report, not that anyone acted on it. Defaulted so
    /// existing stores migrate without a schema version bump.
    public var ackCount: Int = 0

    public init(
        id: String, deviceProfileID: String, threadID: String, senderKey: String, senderDisplayName: String,
        severityRawValue: Int, codesText: String, freetext: String,
        firstHeardAt: Date = .now, lastHeardAt: Date = .now, isResolved: Bool = false, ackSentAt: Date? = nil
    ) {
        self.id = id
        self.deviceProfileID = deviceProfileID
        self.threadID = threadID
        self.senderKey = senderKey
        self.senderDisplayName = senderDisplayName
        self.severityRawValue = severityRawValue
        self.codesText = codesText
        self.freetext = freetext
        self.firstHeardAt = firstHeardAt
        self.lastHeardAt = lastHeardAt
        self.isResolved = isResolved
        self.ackSentAt = ackSentAt
    }

    var severity: MECPSeverity { MECPSeverity(rawValue: severityRawValue) ?? .routine }
    public var codes: [String] { codesText.split(separator: " ").map(String.init) }
    public var isDrill: Bool { codes.contains { MECPCode.isDrill($0) } }
}
