//
//  NotificationGate.swift
//  SwiftMesh
//
//  The pure decisions behind incoming-message alerts, kept out of
//  MessagingCenter so they can be unit-tested without a session or store.
//

import Foundation

enum NotificationGate {
    /// Whether an incoming message should alert.
    ///
    /// - Parameters:
    ///   - level: The conversation's notification setting.
    ///   - mentioned: Whether the message mentions this node. Pass `true`
    ///     for a direct message, which is always addressed to this node.
    ///   - watchedSender: A watched channel sender alerts even over a muted
    ///     or Mentions Only channel.
    ///   - report: A parsed emergency report, if the text is one.
    static func shouldNotify(
        level: ConversationNotificationLevel,
        mentioned: Bool,
        watchedSender: Bool = false,
        report: MECPReport?
    ) -> Bool {
        if watchedSender || bypassesMute(report) { return true }
        switch level {
        case .all: return true
        case .mentions: return mentioned
        case .mute: return false
        }
    }

    /// A real (not drill, not a response) report at a severity that
    /// overrides mute, such as MAYDAY.
    static func bypassesMute(_ report: MECPReport?) -> Bool {
        guard let report, !report.isDrill, !report.isResponse else { return false }
        return report.severity.bypassesMute
    }

    /// Whether `ack` acknowledges an incident with `incidentCodes`: every
    /// code of the incident must be echoed. An ack doesn't name whose
    /// report it answers, so this is matched by codes within one thread.
    static func acknowledgement(_ ack: MECPReport, matches incidentCodes: [String]) -> Bool {
        guard ack.isResponse, ack.isDrill == incidentCodes.contains(where: MECPCode.isDrill) else { return false }
        let echoed = Set(ack.echoedCodes.map { $0.uppercased() })
        guard !echoed.isEmpty, !incidentCodes.isEmpty else { return false }
        return Set(incidentCodes.map { $0.uppercased() }).isSubset(of: echoed)
    }
}
