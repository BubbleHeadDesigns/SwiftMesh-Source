//
//  StatusView.swift
//  SwiftMeshWatch
//
//  The radio at a glance: connection, battery, last signal readings and
//  how busy the mesh is, as last reported by the phone.
//

import SwiftUI

struct StatusView: View {
    @Environment(WatchConnectivityClient.self) private var client

    var body: some View {
        NavigationStack {
            List {
                if let status = client.status {
                    connectionSection(status)
                    radioSection(status)
                    meshSection(status)
                    Section {
                        LabeledContent("Updated") {
                            Text(status.updatedAt, style: .relative)
                        }
                        if !client.isPhoneReachable {
                            Text("iPhone not reachable. Showing the last update.")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "No Status Yet",
                        systemImage: "antenna.radiowaves.left.and.right.slash",
                        description: Text("Open SwiftMesh on your iPhone and connect a node.")
                    )
                }
            }
            .navigationTitle("Status")
        }
    }

    private func isLive(_ status: WatchStatusSummary) -> Bool {
        status.isConnected && !status.isStale()
    }

    @ViewBuilder
    private func connectionSection(_ status: WatchStatusSummary) -> some View {
        Section {
            HStack {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(isLive(status) ? .green : .gray)
                VStack(alignment: .leading) {
                    Text(status.deviceDisplayName ?? "SwiftMesh").font(.headline).lineLimit(1)
                    Text(isLive(status) ? "Connected" : "Not connected")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if status.totalUnreadCount > 0 {
                LabeledContent("Unread", value: "\(status.totalUnreadCount)")
            }
        }
    }

    @ViewBuilder
    private func radioSection(_ status: WatchStatusSummary) -> some View {
        Section("Radio") {
            if let percent = status.batteryPercent, let millivolts = status.batteryMillivolts {
                LabeledContent("Battery") {
                    Text("≈\(percent)% · \(String(format: "%.2f", Double(millivolts) / 1000)) V")
                }
            }
            if let rssi = status.rssi {
                LabeledContent("Last RSSI", value: "\(rssi) dBm")
            }
            if let snr = status.snr {
                LabeledContent("Last SNR", value: String(format: "%.1f dB", snr))
            }
            if status.batteryMillivolts == nil, status.rssi == nil, status.snr == nil {
                Text("No readings yet").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func meshSection(_ status: WatchStatusSummary) -> some View {
        Section("Mesh") {
            if let heard = status.nodesHeardLastHour {
                LabeledContent("Heard (1 h)", value: "\(heard)")
            }
            if let contacts = status.contactCount {
                LabeledContent("Contacts", value: "\(contacts)")
            }
            if let repeaters = status.repeaterCount {
                LabeledContent("Repeaters", value: "\(repeaters)")
            }
            if let sender = status.lastSender {
                LabeledContent("Last From") {
                    VStack(alignment: .trailing) {
                        Text(sender).lineLimit(1)
                        if let at = status.lastMessageAt {
                            Text(at, style: .relative).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}
