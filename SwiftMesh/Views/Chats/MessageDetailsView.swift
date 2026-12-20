//
//  MessageDetailsView.swift
//  SwiftMesh
//
//  Per-message detail sheet reachable from the transcript context menu.
//  Works for both outgoing and incoming messages: outgoing rows surface
//  delivery/ACK/relay evidence, incoming rows surface radio measurements
//  and the correlated per-hop path (when one was captured — see
//  MessagingCenter.correlatePath for why it can be absent).
//

import SwiftUI
import MeshCore

struct MessageDetailsView: View {
    let message: PersistedMessage
    let senderDisplayName: String

    @Environment(\.dismiss) private var dismiss
    private let actionToast = ActionToastCenter.shared

    var body: some View {
        NavigationStack {
            Form {
                messageSection
                if message.isOutgoing {
                    deliverySection
                } else {
                    signalSection
                }
                identitySection
            }
            .actionToastSurface()
            .navigationTitle("Message Details")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Copy All", systemImage: "doc.on.doc") {
                        copyAll()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 460)
        #endif
    }

    private var messageSection: some View {
        Section("Message") {
            if !message.text.isEmpty {
                Text(message.text)
                    .font(.body)
                    .textSelection(.enabled)
            }
            if message.imageData != nil {
                LabeledContent("Attachment", value: "Photo")
            }
            LabeledContent("From", value: senderDisplayName)
            LabeledContent("Kind", value: kindLabel)
            LabeledContent(message.isOutgoing ? "Sent" : "Sender timestamp") {
                Text(message.senderTimestamp, format: .dateTime.year().month().day().hour().minute().second())
            }
            if !message.isOutgoing {
                LabeledContent("Received") {
                    Text(message.receivedAt, format: .dateTime.year().month().day().hour().minute().second())
                }
            }
            if message.textTypeRawValue != 0 {
                LabeledContent("Text type", value: textTypeLabel)
            }
            if message.isBookmarked {
                LabeledContent("Bookmarked", value: "Yes")
            }
        }
    }

    private var deliverySection: some View {
        Section("Delivery") {
            LabeledContent("Status", value: deliveryStatusLabel)
            if message.retryCount > 0 {
                LabeledContent("Retries", value: "\(message.retryCount)")
            }
            if let ackHex = message.expectedAckHex, !ackHex.isEmpty {
                LabeledContent("Expected ACK", value: ackHex.uppercased())
                    .textSelection(.enabled)
            }
            if message.heardRepeats > 0 {
                LabeledContent("Repeats heard", value: "\(message.heardRepeats)")
            }
            if !message.observedRepeaterNames.isEmpty {
                LabeledContent("Relayed by", value: message.observedRepeaterNames.joined(separator: ", "))
            }
        }
    }

    private var signalSection: some View {
        Section("Radio") {
            if let snr = message.snr {
                LabeledContent("SNR", value: String(format: "%.1f dB", snr))
            }
            if let rssi = message.rssi {
                LabeledContent("RSSI", value: "\(rssi) dBm")
            }
            if let pathLength = message.pathLength {
                if let decoded = decodePathLen(pathLength), decoded.hopCount > 0 {
                    LabeledContent("Hops", value: "\(decoded.hopCount)")
                } else {
                    LabeledContent("Routing", value: "Direct or flood")
                }
            }
            if let hops = message.pathHopsHex, !hops.isEmpty {
                LabeledContent("Path") {
                    Text(hops.split(separator: ",").joined(separator: " → ").uppercased())
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
            if message.heardRepeats > 0 {
                LabeledContent("Repeats heard", value: "\(message.heardRepeats)")
            }
            if message.snr == nil && message.rssi == nil && message.pathHopsHex == nil {
                Text("No radio measurements were captured for this message.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var identitySection: some View {
        let rows = identityRows
        if !rows.isEmpty {
            Section("Identity") {
                ForEach(rows, id: \.label) { row in
                    LabeledContent(row.label) {
                        Text(row.value.uppercased())
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private var identityRows: [(label: String, value: String)] {
        var rows: [(String, String)] = []
        if let peer = message.peerPublicKeyHex, !peer.isEmpty {
            rows.append(("Peer key", peer))
        }
        if let sender = message.senderPublicKeyPrefixHex, !sender.isEmpty {
            rows.append(("Sender prefix", sender))
        }
        if let author = message.roomAuthorPrefixHex, !author.isEmpty {
            rows.append(("Room author prefix", author))
        }
        if let index = message.channelIndex {
            rows.append(("Channel index", "\(index)"))
        }
        return rows
    }

    private var kindLabel: String {
        switch message.kind {
        case .direct: message.isOutgoing ? "Direct message (sent)" : "Direct message (received)"
        case .room: message.isOutgoing ? "Room post (sent)" : "Room post (received)"
        case .channel: message.isOutgoing ? "Channel broadcast (sent)" : "Channel broadcast (received)"
        }
    }

    private var textTypeLabel: String {
        switch message.textTypeRawValue {
        case 1: "Command"
        case 2: "Signed"
        default: "Type \(message.textTypeRawValue)"
        }
    }

    private var deliveryStatusLabel: String {
        switch message.deliveryStatus {
        case .sending: "Sending…"
        case .sent: "Sent — awaiting acknowledgement"
        case .acknowledged: "Acknowledged"
        case .failed: "Failed"
        case .notApplicable: "Broadcast (no per-recipient ACK)"
        }
    }

    private func copyAll() {
        var lines: [String] = []
        lines.append("From: \(senderDisplayName)")
        lines.append("Kind: \(kindLabel)")
        lines.append("Timestamp: \(message.senderTimestamp.formatted(.dateTime))")
        if !message.isOutgoing { lines.append("Received: \(message.receivedAt.formatted(.dateTime))") }
        if message.isOutgoing { lines.append("Status: \(deliveryStatusLabel)") }
        if let snr = message.snr { lines.append(String(format: "SNR: %.1f dB", snr)) }
        if let rssi = message.rssi { lines.append("RSSI: \(rssi) dBm") }
        if let hops = message.pathHopsHex, !hops.isEmpty { lines.append("Path: \(hops)") }
        if message.heardRepeats > 0 { lines.append("Repeats heard: \(message.heardRepeats)") }
        for row in identityRows { lines.append("\(row.label): \(row.value)") }
        if !message.text.isEmpty { lines.append("Text: \(message.text)") }
        let details = lines.joined(separator: "\n")
        #if canImport(UIKit)
        UIPasteboard.general.string = details
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(details, forType: .string)
        #endif
        actionToast.show("Details copied")
    }
}
