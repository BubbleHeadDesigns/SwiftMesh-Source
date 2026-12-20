//
//  NodeDiscoveryView.swift
//  SwiftMesh
//
//  A dedicated UI for the MeshCore node-discovery control protocol. A
//  response may carry only an 8-byte public-key prefix, so only full keys
//  can be saved as addressable contacts.
//

import Foundation
import MeshCore
import SwiftData
import SwiftUI

struct NodeDiscoveryView: View {
    let diagnostics: DiagnosticsService
    let deviceProfileID: String

    @Environment(\.modelContext) private var modelContext
    @State private var sortOrder = DiscoverySort.signal
    @State private var savedContactIDs: Set<String> = []

    @Query private var contacts: [PersistedContact]
    @State private var locationReason = "discovery-" + UUID().uuidString

    @State private var expiredFix: Date?

    private func distances(from here: RouteOrigin?) -> [String: Double] {
        guard let here else { return [:] }
        let candidates = RepeaterResolver.candidates(
            contacts: contacts.filter { $0.deviceProfileID == deviceProfileID },
            heard: Array(HeardNodeDirectory.shared.entries.values))
        return DiscoveryRanking.distances(candidates, here: here)
    }

    private func results(_ distances: [String: Double]) -> [DiscoverResponse] {
        diagnostics.discoveredNodes.sorted { lhs, rhs in
            switch sortOrder {
            case .distance:
                (distances[lhs.publicKey.hexString.lowercased()] ?? .infinity, lhs.publicKey.hexString)
                    < (distances[rhs.publicKey.hexString.lowercased()] ?? .infinity, rhs.publicKey.hexString)
            case .signal:
                lhs.snr > rhs.snr
            case .hops:
                lhs.pathLength < rhs.pathLength
            case .identifier:
                lhs.publicKey.hexString < rhs.publicKey.hexString
            }
        }
    }

    var body: some View {
        let timestamp = sortOrder == .distance ? LocationManager.shared.currentFixTimestamp : nil
        let here = timestamp != nil && timestamp != expiredFix ? RouteOrigin.current() : nil
        let distances = distances(from: here)
        let results = results(distances)
        List {
            Section {
                Button(diagnostics.isDiscovering ? "Scanning..." : "Scan for Nodes") {
                    Task { await diagnostics.discoverNodes() }
                }
                .disabled(diagnostics.isDiscovering)

                Picker("Sort", selection: $sortOrder) {
                    ForEach(DiscoverySort.allCases) { order in
                        Text(order.title).tag(order)
                    }
                }
                .pickerStyle(.segmented)
                if sortOrder == .distance {
                    Text(here == nil
                         ? "Waiting for a recent position. Check location access."
                         : "Estimates use saved or heard positions. Unknown and ambiguous matches appear last.")
                        .font(.caption)
                }
            } footer: {
                Text("Discovery responses are only nodes that replied during this scan. It is not a complete map of the mesh.")
            }

            if results.isEmpty && !diagnostics.isDiscovering {
                ContentUnavailableView(
                    "No Nodes Found",
                    systemImage: "dot.radiowaves.left.and.right",
                    description: Text("Start a scan to listen for node-discovery responses. Only repeaters and sensor nodes in direct radio range answer — companion nodes announce themselves via advertisements instead, so they never appear here.")
                )
            } else {
                Section("Responses (\(results.count))") {
                    ForEach(results, id: \.publicKey) { node in
                        discoveryRow(node, meters: distances[node.publicKey.hexString.lowercased()])
                    }
                }
            }
        }
        .navigationTitle("Discover Nodes")
        .task(id: timestamp) {
            // Expire rendered distances even when no new fix arrives.
            guard let timestamp else { return }
            let remaining = timestamp.timeIntervalSinceNow + RouteOrigin.maximumAge
            if remaining > 0 {
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            }
            if !Task.isCancelled { expiredFix = timestamp }
        }
        .onChange(of: sortOrder, initial: true) { _, order in
            if order == .distance {
                LocationManager.shared.requestAuthorization()
                LocationManager.shared.startOriginUpdates(reason: locationReason)
            } else {
                LocationManager.shared.stopOriginUpdates(reason: locationReason)
            }
        }
        .onDisappear { LocationManager.shared.stopOriginUpdates(reason: locationReason) }
    }

    @ViewBuilder
    private func discoveryRow(_ node: DiscoverResponse, meters: Double?) -> some View {
        let key = node.publicKey.hexString
        let hasFullKey = node.publicKey.count == 32
        let isSaved = savedContactIDs.contains(key)

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(key)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1)
                Spacer()
                Text("Type 0x\(String(node.nodeType, radix: 16, uppercase: true))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Label("\(node.pathLength) hop\(node.pathLength == 1 ? "" : "s")", systemImage: "arrow.triangle.branch")
                Label(String(format: "%.1f dB", node.snr), systemImage: "waveform.path.ecg")
                Label("\(node.rssi) dBm", systemImage: "antenna.radiowaves.left.and.right")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if sortOrder == .distance {
                if let meters {
                    Text("≈ \(meters / 1000, specifier: "%.2f") km")
                } else {
                    Text("Distance unknown")
                }
            }

            if hasFullKey {
                Button(isSaved ? "Saved to Contacts" : "Save as Contact") {
                    Task { await save(node) }
                }
                .disabled(isSaved)
            } else {
                Text("This response contains only a public-key prefix, so it cannot be saved as an addressable contact.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func save(_ node: DiscoverResponse) async {
        let key = node.publicKey.hexString
        guard node.publicKey.count == 32 else { return }
        let name = "Discovered \(key.prefix(12))"
        // Add it to the companion first. Saving only to the local list
        // showed a contact the node itself didn't know, so DMs and admin
        // actions to it failed.
        do {
            try await diagnostics.addDiscoveredContact(publicKey: node.publicKey, nodeType: node.nodeType, name: name)
        } catch {
            ActionToastCenter.shared.show("Couldn't add to the node: \(error.localizedDescription)")
            return
        }
        let recordID = "\(deviceProfileID):\(key)"
        let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.id == recordID })
        if (try? modelContext.fetch(descriptor).first) == nil {
            modelContext.insert(PersistedContact(
                id: recordID,
                deviceProfileID: deviceProfileID,
                publicKeyHex: key,
                typeRawValue: node.nodeType,
                flagsRawValue: 0,
                advertisedName: name,
                lastAdvertisement: .now,
                lastModified: .now,
                latitude: 0,
                longitude: 0,
                outPathLength: 0xFF,
                outPathHex: ""
            ))
            try? modelContext.save()
        }
        savedContactIDs.insert(key)
        HapticsPlayer.messageSent()
        ActionToastCenter.shared.show("Saved to contacts")
    }
}

private enum DiscoverySort: String, CaseIterable, Identifiable {
    case signal
    case hops
    case identifier
    case distance

    var id: String { rawValue }
    var title: String {
        switch self {
        case .signal: "Signal"
        case .hops: "Hops"
        case .identifier: "ID"
        case .distance: "Distance"
        }
    }
}
