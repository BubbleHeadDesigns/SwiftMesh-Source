//
//  QuickReplyOptions.swift
//  SwiftMesh
//
//  Settings for Quick Reply (a message's long-press menu): which reception
//  details the drafted reply includes, and the location label it uses.
//  Shared by ChatDetailView, which builds the reply, and AppSettingsView,
//  which edits these.
//

import Foundation

enum QuickReplyOptions {
    static let includeLocationKey = "quickReplyIncludeLocation"
    static let includeSignalKey = "quickReplyIncludeSignal"
    static let includeHopsKey = "quickReplyIncludeHops"
    static let includeTimeKey = "quickReplyIncludeTime"
    /// Free text set in Settings. Empty means "use the connected node's own
    /// position, named by reverse geocoding".
    static let locationLabelKey = "quickReplyLocationLabel"

    /// The reply's detail fields, in the order they're dropped last-first if
    /// the reply would exceed what one mesh message can carry.
    static func details(
        locationLabel: String?,
        snr: Double?,
        rssi: Int?,
        hopDetail: String?,
        heardRepeats: Int,
        receivedAt: Date,
        includeLocation: Bool,
        includeSignal: Bool,
        includeHops: Bool,
        includeTime: Bool
    ) -> [String] {
        var details: [String] = []
        if includeLocation, let locationLabel, !locationLabel.isEmpty {
            details.append(locationLabel)
        }
        if includeSignal {
            if let snr { details.append(String(format: "SNR %.1f dB", snr)) }
            if let rssi { details.append("RSSI \(rssi) dBm") }
        }
        if includeHops {
            if let hopDetail { details.append(hopDetail) }
            if heardRepeats > 0 { details.append("\(heardRepeats) repeat(s) heard") }
        }
        if includeTime {
            details.append("rx \(receivedAt.formatted(date: .omitted, time: .shortened))")
        }
        return details
    }
}
