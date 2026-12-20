//
//  SensorDashboardView.swift
//  SwiftMesh
//
//  Compares telemetry from several nodes side by side: one row per
//  measurement (sensor type + LPP channel), one column per node. Readings
//  are requested on demand, one node at a time, since each request is a
//  round trip over the mesh. The chosen nodes are remembered per device.
//

import SwiftUI
import SwiftData
import MeshCore

/// Builds the comparison grid. Separate from the view so it can be tested.
enum SensorComparison {
    struct Row: Identifiable, Equatable {
        /// "<type>#<channel>", stable across refreshes.
        let id: String
        let title: String
        /// One entry per node column, in column order; nil when that node
        /// didn't report this measurement.
        let values: [String?]
    }

    static func rows(columns: [[LPPDataPoint]]) -> [Row] {
        var order: [String] = []
        var titles: [String: String] = [:]
        var channelsByType: [String: Set<UInt8>] = [:]
        for points in columns {
            for point in points {
                let id = "\(point.type.rawValue)#\(point.channel)"
                if titles[id] == nil {
                    order.append(id)
                    titles[id] = point.typeName
                }
                channelsByType[point.typeName, default: []].insert(point.channel)
            }
        }
        return order.map { id in
            let base = titles[id] ?? id
            // Only mention the channel when a type appears on more than one,
            // e.g. two temperature probes on the same node.
            let channel = id.split(separator: "#").last.map(String.init) ?? ""
            let title = (channelsByType[base]?.count ?? 0) > 1 ? "\(base) (ch \(channel))" : base
            let values = columns.map { points in
                points.first { "\($0.type.rawValue)#\($0.channel)" == id }?.formattedValue
            }
            return Row(id: id, title: title, values: values)
        }
    }
}

struct SensorDashboardView: View {
    let connection: DeviceConnection
    @Query private var contacts: [PersistedContact]
    @AppStorage private var selectedKeysRaw: String

    @State private var readings: [String: [LPPDataPoint]] = [:]
    @State private var failures: [String: String] = [:]
    @State private var refreshedAt: [String: Date] = [:]
    @State private var refreshingKey: String?
    @State private var showingPicker = false

    init(connection: DeviceConnection) {
        self.connection = connection
        let profileID = connection.profileID
        _contacts = Query(
            filter: #Predicate<PersistedContact> { $0.deviceProfileID == profileID },
            sort: \.advertisedName
        )
        _selectedKeysRaw = AppStorage(wrappedValue: "", "sensorDashboard.\(profileID)")
    }

    private var selectedKeys: [String] {
        selectedKeysRaw.split(separator: ",").map(String.init)
    }

    private var selectedContacts: [PersistedContact] {
        selectedKeys.compactMap { key in contacts.first { $0.publicKeyHex == key } }
    }

    var body: some View {
        List {
            if selectedContacts.isEmpty {
                ContentUnavailableView {
                    Label("No Sensors Chosen", systemImage: "sensor")
                } description: {
                    Text("Choose the nodes to compare. Each one is asked for its telemetry when you refresh.")
                } actions: {
                    Button("Choose Nodes") { showingPicker = true }
                }
            } else {
                Section {
                    comparisonGrid
                } footer: {
                    Text("Nodes only answer telemetry requests if they allow it for your node.")
                }
                Section("Nodes") {
                    ForEach(selectedContacts) { contact in
                        nodeStatusRow(contact)
                    }
                }
            }
        }
        .navigationTitle("Sensor Dashboard")
        .onChange(of: connection.currentSession.map(ObjectIdentifier.init)) {
            readings.removeAll()
            refreshedAt.removeAll()
            failures.removeAll()
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await refreshAll() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(selectedContacts.isEmpty || refreshingKey != nil || connection.currentSession == nil)
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("Choose Nodes", systemImage: "checklist") { showingPicker = true }
                    .disabled(refreshingKey != nil)
            }
        }
        .sheet(isPresented: $showingPicker) {
            SensorPicker(contacts: contacts.filter { !$0.advertisedName.hasPrefix("#") }, selectedKeysRaw: $selectedKeysRaw)
        }
    }

    private var comparisonGrid: some View {
        let columns = selectedContacts
        let rows = SensorComparison.rows(columns: columns.map { readings[$0.publicKeyHex] ?? [] })
        return ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    Text("")
                    ForEach(columns) { contact in
                        Text(contact.advertisedName).font(.caption.bold()).lineLimit(1)
                    }
                }
                Divider()
                if rows.isEmpty {
                    Text("No readings yet — tap Refresh.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    GridRow {
                        Text(row.title).font(.caption)
                        ForEach(Array(row.values.enumerated()), id: \.offset) { _, value in
                            Text(value ?? "—")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(value == nil ? .secondary : .primary)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func nodeStatusRow(_ contact: PersistedContact) -> some View {
        HStack {
            Text(contact.advertisedName)
            Spacer()
            if refreshingKey == contact.publicKeyHex {
                ProgressView()
            } else if let failure = failures[contact.publicKeyHex] {
                Text(failure).font(.caption).foregroundStyle(Color.accessibleError).lineLimit(2)
            } else if let date = refreshedAt[contact.publicKeyHex] {
                Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func refreshAll() async {
        guard refreshingKey == nil, let session = connection.currentSession else { return }
        defer { refreshingKey = nil }
        for contact in selectedContacts {
            guard !Task.isCancelled, connection.currentSession === session else { return }
            let key = contact.publicKeyHex
            readings[key] = nil
            refreshedAt[key] = nil
            guard let publicKey = Data(hexString: key), publicKey.count == 32 else {
                failures[key] = "Invalid node key"
                continue
            }
            refreshingKey = key
            do {
                let response = try await RouteObservation.query(connection, session, contact) {
                    try await session.requestTelemetry(from: publicKey, evidence: $0)
                }
                guard connection.currentSession === session, !Task.isCancelled else { return }
                let points = response.dataPoints
                guard !points.isEmpty else {
                    failures[key] = "No readings"
                    continue
                }
                readings[key] = points
                refreshedAt[key] = response.timestamp ?? .now
                failures[key] = nil
            } catch {
                guard connection.currentSession === session, !Task.isCancelled else { return }
                failures[key] = "No answer"
            }
        }
    }
}

private struct SensorPicker: View {
    let contacts: [PersistedContact]
    @Binding var selectedKeysRaw: String
    @Environment(\.dismiss) private var dismiss

    private var selected: [String] {
        selectedKeysRaw.split(separator: ",").map(String.init)
    }

    var body: some View {
        NavigationStack {
            List(contacts) { contact in
                Button {
                    toggle(contact.publicKeyHex)
                } label: {
                    HStack {
                        Text(contact.advertisedName)
                        Spacer()
                        if selected.contains(contact.publicKeyHex) {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected.contains(contact.publicKeyHex) ? .isSelected : [])
            }
            .navigationTitle("Choose Nodes")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 420)
        #endif
    }

    private func toggle(_ key: String) {
        var keys = selected
        if let index = keys.firstIndex(of: key) {
            keys.remove(at: index)
        } else {
            keys.append(key)
        }
        selectedKeysRaw = keys.joined(separator: ",")
    }
}
