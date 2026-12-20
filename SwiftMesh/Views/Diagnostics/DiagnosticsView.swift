//
//  DiagnosticsView.swift
//  SwiftMesh
//

import SwiftUI
import SwiftData
import Charts
import MeshCore

/// The groups the Diagnostics sections are split into, shown as a segmented
/// control at the top instead of one long form.
private enum DiagnosticsGroup: String, CaseIterable, Identifiable {
    case overview = "Dashboard"
    case tools = "Tools"
    case logs = "Logs"

    var id: Self { self }
    // Literals so the build extracts them into the String Catalog (see
    // DeviceSettingsGroup.title).
    var title: LocalizedStringKey {
        switch self {
        case .overview: "Dashboard"
        case .tools: "Tools"
        case .logs: "Logs"
        }
    }
}

struct DiagnosticsView: View {
    let connection: DeviceConnection
    let services: DeviceServices

    @State private var group: DiagnosticsGroup = .overview
    @AppStorage(DiagnosticsService.movementMetersKey) private var telemetryPushMovementMeters = 0.0
    /// A screen opened from a Dashboard card or quick action.
    @State private var dashboardDestination: DashboardDestination?

    @Query private var contacts: [PersistedContact]
    @State private var selectedContact: PersistedContact?
    @State private var showingDebugConsole = false
    @State private var showingRawLog = false
    @State private var exportedLogURL: URL?
    @State private var exportedCSVURL: URL?
    private let actionToast = ActionToastCenter.shared

    private var diagnostics: DiagnosticsService { services.diagnostics }

    init(connection: DeviceConnection, services: DeviceServices) {
        self.connection = connection
        self.services = services
        let profileID = connection.profileID
        _contacts = Query(filter: #Predicate<PersistedContact> { $0.deviceProfileID == profileID }, sort: \.advertisedName)
    }

    @AppStorage(DashboardBackgroundSettings.styleKey) private var dashboardBackgroundStyle = DashboardBackgroundStyle.none.rawValue

    private var hasCustomBackground: Bool {
        group == .overview && dashboardBackgroundStyle != DashboardBackgroundStyle.none.rawValue
    }

    var body: some View {
        NavigationStack {
            Form {
                switch group {
                case .overview:
                    Section {
                        DashboardCards(
                            connection: connection,
                            services: services,
                            contacts: contacts,
                            open: { dashboardDestination = $0 },
                            showTools: { group = .tools }
                        )
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                    }

                    // Own View type: rxHealthSummary is recomputed from rxLog,
                    // which grows on every received packet. Read here in the
                    // parent body, it made the entire Form re-render per
                    // packet, which the split-out sections below exist to avoid.
                    NetworkSnapshotSection(diagnostics: diagnostics)

                    Section("This Device", symbol: "antenna.radiowaves.left.and.right", tint: .blue) {
                        HStack {
                            Button("Refresh Stats") {
                                actionToast.show("Refreshing stats…")
                                Task {
                                    await diagnostics.refreshStats()
                                    // Failures land in lastError at the top of
                                    // the form, off-screen from this button —
                                    // report the outcome where the user is.
                                    actionToast.show(diagnostics.lastError == nil ? "Stats updated" : "Stats refresh failed — check the connection")
                                }
                            }
                            Spacer()
                            Button(diagnostics.isMonitoringRadio ? "Stop Monitor" : "Live Monitor") {
                                if diagnostics.isMonitoringRadio {
                                    diagnostics.stopRadioMonitoring()
                                } else {
                                    diagnostics.startRadioMonitoring()
                                }
                            }
                        }
                        // Two buttons in one Form row: without a style, a
                        // tap anywhere in the row ran both, so Refresh Stats
                        // also started Live Monitor.
                        .buttonStyle(.borderless)
                        if let battery = diagnostics.battery {
                            LabeledContent("Battery", value: "\(battery.level) mV")
                        }
                        if let core = diagnostics.coreStats {
                            LabeledContent("Uptime", value: "\(core.uptimeSeconds / 3600) h")
                            LabeledContent("Queue", value: "\(core.queueLength)")
                            LabeledContent("Errors", value: "\(core.errors)")
                        }
                        if let radio = diagnostics.radioStats {
                            LabeledContent("Noise Floor", value: "\(radio.noiseFloor) dBm")
                            LabeledContent("Last RSSI", value: "\(radio.lastRSSI) dBm")
                            LabeledContent("Last SNR", value: String(format: "%.1f dB", radio.lastSNR))
                            LabeledContent("TX Airtime", value: formattedDuration(radio.txAirtimeSeconds))
                            LabeledContent("RX Airtime", value: formattedDuration(radio.rxAirtimeSeconds))
                        }
                        // Own View type, not inline: `radioHistory` grows on
                        // every Live Monitor sample and `rxLog` (below) on
                        // roughly every received packet. Reading either directly
                        // in this body made the ENTIRE Diagnostics form re-render
                        // per packet — the same pattern behind the Device tab's
                        // scroll stutter (see DeviceTabView's CompanionGPSSection).
                        RadioHistoryChart(diagnostics: diagnostics)
                        if let packets = diagnostics.packetStats {
                            LabeledContent("Packets", value: "\(packets.received) recv / \(packets.sent) sent")
                            LabeledContent("Flood", value: "\(packets.floodRx) recv / \(packets.floodTx) sent")
                            LabeledContent("Direct", value: "\(packets.directRx) recv / \(packets.directTx) sent")
                            LabeledContent("RX Errors", value: "\(packets.receiveErrors)")
                        }
                    }

                    Section("Telemetry Push", symbol: "paperplane.fill", tint: .indigo) {
                        Text("The node sends new readings when they change, for sensors (v1.18+) and repeaters (v1.19+). A repeater only accepts this from someone logged in to it (admin or read-only). Subscriptions expire on the node; SwiftMesh renews them.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Track Movement", selection: $telemetryPushMovementMeters) {
                            Text("Off").tag(0.0)
                            Text("25 m").tag(25.0)
                            Text("100 m").tag(100.0)
                            Text("500 m").tag(500.0)
                            Text("2 km").tag(2_000.0)
                        }
                        Text("For a sensor with GPS (v1.19+): also send its position when it has moved this far. Applies the next time push is turned on.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if diagnostics.telemetryPushEnabled {
                            if let date = diagnostics.telemetryExpiresAt {
                                LabeledContent("Confirmed until", value: date.formatted(date: .abbreviated, time: .standard))
                            }
                            Button("Disable Telemetry Push", role: .destructive) {
                                Task { await diagnostics.disableTelemetryPush() }
                            }
                        } else if let selectedContact {
                            LabeledContent("Node", value: selectedContact.advertisedName)
                            Button("Enable Telemetry Push") {
                                Task { await diagnostics.enableTelemetryPush(for: selectedContact) }
                            }
                            .disabled(diagnostics.telemetryBusy)
                        } else {
                            Text("Select a sensor or repeater under Tools > Ping / Trace to enable push telemetry.")
                                .foregroundStyle(.secondary)
                        }
                        if let status = diagnostics.telemetryPushStatus {
                            Text(status)
                                .font(.caption)
                                .foregroundStyle(diagnostics.telemetryPushNeedsAttention ? Color.accessibleError : .secondary)
                        }
                        if let telemetry = diagnostics.lastPushedTelemetry {
                            ForEach(Array(telemetry.dataPoints.enumerated()), id: \.offset) { _, point in
                                LabeledContent(point.typeName, value: point.formattedValue)
                            }
                            Text("Source \(telemetry.publicKeyPrefix.hexString) · \(telemetry.timestamp?.formatted() ?? "time unavailable")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                case .tools:
                    Section("Ping / Trace", symbol: "point.topleft.down.to.point.bottomright.curvepath", tint: .teal) {
                        Picker("Target", selection: $selectedContact) {
                            Text("None").tag(PersistedContact?.none)
                            ForEach(contacts) { Text($0.advertisedName).tag(Optional($0)) }
                        }
                        Button("Ping") {
                            guard let selectedContact else { return }
                            actionToast.show("Pinging \(selectedContact.advertisedName)…")
                            Task { await diagnostics.ping(selectedContact) }
                        }
                        .disabled(selectedContact == nil)
                        if let result = diagnostics.lastPingResult {
                            Text(result).font(.caption).foregroundStyle(.secondary)
                        }
                        Button("Trace Path") {
                            guard let selectedContact else { return }
                            actionToast.show("Trace started")
                            Task { await diagnostics.tracePath(to: selectedContact) }
                        }
                        .disabled(selectedContact == nil)
                        Button("Average Trace (3 samples)") {
                            guard let selectedContact else { return }
                            actionToast.show("Running 3 traces…")
                            Task { await diagnostics.tracePathAverage(to: selectedContact) }
                        }
                        .disabled(selectedContact == nil)
                        if let trace = diagnostics.lastTrace {
                            ForEach(Array(trace.path.enumerated()), id: \.offset) { _, node in
                                Text("hop: SNR \(node.snr, specifier: "%.1f") dB")
                            }
                        }
                        if let average = diagnostics.lastTraceAverage {
                            Text("Averaged \(average.completedAttempts) of \(average.requestedAttempts) traces")
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(Array(average.hopSNRAverages.enumerated()), id: \.offset) { index, snr in
                                Text("hop \(index + 1) average: \(snr, specifier: "%.1f") dB")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let trend = diagnostics.traceSignalTrend {
                            Text("Recent trace signals: \(trend.summary)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section("Channel", symbol: "waveform", tint: .blue) {
                        NavigationLink("Airtime Calculator") {
                            AirtimeView(radio: connection.selfInfo)
                        }
                        NavigationLink("Link Budget") {
                            LinkBudgetView(radioPower: connection.selfInfo.map { Int($0.txPower) })
                        }
                        NavigationLink("Spectrum") {
                            SpectrumView(diagnostics: diagnostics)
                        }
                        Text("Noise floor, signal margin, packets per minute and live traffic on your frequency.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section("Coverage", symbol: "map.fill", tint: .green) {
                        NavigationLink("Wardrive") {
                            WardriveView(wardrive: services.wardrive)
                        }
                        Text("Map which repeaters you can reach as you move, and upload the results.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section("Sensors", symbol: "sensor.fill", tint: .orange) {
                        NavigationLink("Sensor Dashboard") {
                            SensorDashboardView(connection: connection)
                        }
                        Text("Compare telemetry from several nodes side by side.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section("Discover Nearby Nodes", symbol: "dot.radiowaves.up.forward", tint: .orange) {
                        NavigationLink("Open Discovery") {
                            NodeDiscoveryView(diagnostics: diagnostics, deviceProfileID: connection.profileID)
                        }
                        Button(diagnostics.isDiscovering ? "Scanning…" : "Scan (8s)") {
                            Task { await diagnostics.discoverNodes() }
                        }
                        .disabled(diagnostics.isDiscovering)
                        ForEach(Array(diagnostics.discoveredNodes.enumerated()), id: \.offset) { _, node in
                            HStack {
                                Text(node.publicKey.hexString.prefix(16) + "…")
                                    .font(.system(.caption, design: .monospaced))
                                Spacer()
                                Text("SNR \(node.snr, specifier: "%.1f") · \(node.pathLength) hop(s)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if !diagnostics.isDiscovering && diagnostics.discoveredNodes.isEmpty {
                            Text("No responses yet - tap Scan or open Discovery for sortable results and contact actions.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                case .logs:
                    // See RadioHistoryChart above for why this is its own View.
                    RXLogSection(diagnostics: diagnostics, showingRawLog: $showingRawLog)

                    Section("Export & Debug", symbol: "square.and.arrow.up.fill", tint: .gray) {
                        Button("Prepare Export") {
                            exportedLogURL = writeExport()
                            actionToast.show(exportedLogURL != nil ? "Log ready — tap Share below" : "Nothing to export yet")
                        }
                        if let exportedLogURL {
                            ShareLink(item: exportedLogURL)
                        }
                        Button("Prepare RX CSV") {
                            exportedCSVURL = writeRXCSV()
                            actionToast.show(exportedCSVURL != nil ? "CSV ready — tap Share below" : "Nothing to export yet")
                        }
                        if let exportedCSVURL {
                            ShareLink(item: exportedCSVURL, preview: SharePreview("SwiftMesh RX Log CSV")) {
                                Label("Share RX CSV", systemImage: "tablecells")
                            }
                        }
                        Button("Debug Console") { showingDebugConsole = true }
                    }
                }
            }
            .formStyle(.grouped)
            // A custom Dashboard background (Settings › Appearance) shows
            // behind the Overview only; otherwise the usual accent wash.
            .scrollContentBackground(.hidden)
            .background {
                if hasCustomBackground { DashboardBackgroundView() } else { MeshScreenBackground() }
            }
            .environment(\.dashboardCardsTranslucent, hasCustomBackground)
            .refreshable { await diagnostics.refreshStats() }
            .navigationDestination(item: $dashboardDestination) { destination in
                switch destination {
                case .discovery:
                    NodeDiscoveryView(diagnostics: diagnostics, deviceProfileID: connection.profileID)
                case .spectrum:
                    SpectrumView(diagnostics: diagnostics)
                case .wardrive:
                    WardriveView(wardrive: services.wardrive)
                }
            }
            .floatingBar(edge: .top) {
                Picker("Section", selection: $group) {
                    ForEach(DiagnosticsGroup.allCases) { group in
                        Text(group.title).tag(group)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            .keepsNavigationBarVisible()
            .scrollsToTopOnTabSelection(section: group)
            // The Dashboard uses the full width for its card grid.
            .readableContentWidth(group == .overview ? 1_100 : 720)
            .navigationTitle("Diagnostics")
            .connectionMenuToolbar()
            #if os(iOS)
            // See ChatsListView's identical fix — this NavigationStack sits
            // below the custom ConnectionStatusBar, so large-title mode
            // stacked a second block of vertical space under it.
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .sheet(isPresented: $showingRawLog) { RawLogView(entries: diagnostics.rxLog) }
            .sheet(isPresented: $showingDebugConsole) { DebugConsoleView(lines: diagnostics.eventLog) }
        }
    }

    /// Formatter creation is expensive and this runs from `body` rows.
    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private func formattedDuration(_ seconds: UInt32) -> String {
        Self.durationFormatter.string(from: TimeInterval(seconds)) ?? "\(seconds)s"
    }

    private func writeExport() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftMesh-Diagnostics.txt")
        guard (try? diagnostics.exportLogText().write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        return url
    }

    private func writeRXCSV() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftMesh-RX-Log.csv")
        guard (try? diagnostics.exportRXLogCSV().write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        return url
    }
}

/// Noise-floor/RSSI chart for the "This Device" section. Its own View type
/// so `DiagnosticsService.radioHistory` (which grows on every Live Monitor
/// sample) only invalidates this chart, not the whole Diagnostics form.
private struct RadioHistoryChart: View {
    let diagnostics: DiagnosticsService

    var body: some View {
        if !diagnostics.radioHistory.isEmpty {
            Chart(diagnostics.radioHistory) { sample in
                LineMark(x: .value("Time", sample.timestamp), y: .value("dBm", sample.noiseFloor))
                    .foregroundStyle(by: .value("Metric", "Noise floor"))
                LineMark(x: .value("Time", sample.timestamp), y: .value("dBm", sample.rssi))
                    .foregroundStyle(by: .value("Metric", "RSSI"))
            }
            .frame(height: 150)
            .chartYAxisLabel("dBm")
            .chartLegend(position: .bottom)
            .accessibilityLabel("Noise floor and RSSI over time")
            .accessibilityValue(diagnostics.radioStats.map { "Latest noise floor \($0.noiseFloor) dBm, RSSI \($0.lastRSSI) dBm" } ?? "No radio data yet")
            Text("\(diagnostics.radioHistory.count) samples. Live Monitor refreshes every 10 seconds while this device remains connected.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The RX Log section. Its own View type for the same reason as
/// `RadioHistoryChart`: `rxLog` changes on roughly every received packet,
/// and reading it in the parent body re-rendered the entire form each time.
private struct RXLogSection: View {
    let diagnostics: DiagnosticsService
    @Binding var showingRawLog: Bool

    var body: some View {
        if !diagnostics.rxLog.isEmpty {
            let repeatedPackets = diagnostics.repeatedPacketSummaries
            Section("RX Log (\(diagnostics.rxLog.count))", symbol: "list.bullet.rectangle.fill", tint: .gray) {
                if let health = diagnostics.rxHealthSummary {
                    LabeledContent("Local RX Health", value: "\(health.score)/100 · \(health.label)")
                    if let averageSNR = health.averageSNR {
                        LabeledContent("Average RX SNR", value: String(format: "%.1f dB", averageSNR))
                    }
                    if let averageRSSI = health.averageRSSI {
                        LabeledContent("Average RX RSSI", value: String(format: "%.0f dBm", averageRSSI))
                    }
                    Text("Based on the latest \(health.sampleCount) locally heard packets; \(health.repeatedReceptionCount) were repeat receptions. This is not a mesh-wide coverage or delivery score.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !repeatedPackets.isEmpty {
                    DisclosureGroup("Repeatedly Heard Packets") {
                        Text("Each row is one packet heard more than once by this companion. These are observed radio receptions, not named repeaters or a complete route.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(Array(repeatedPackets.prefix(10))) { packet in
                            LabeledContent(packet.packetHash) {
                                Text("\(packet.receptions) receptions · \(packet.snrRangeDescription)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Chart(Array(diagnostics.rxLog.suffix(100).enumerated()), id: \.offset) { offset, entry in
                    if let snr = entry.snr {
                        LineMark(x: .value("Packet", offset), y: .value("SNR", snr))
                    }
                }
                .frame(height: 140)
                .chartXAxis(.hidden)
                .accessibilityLabel("SNR of the last \(min(diagnostics.rxLog.count, 100)) received packets")
                .accessibilityValue(diagnostics.rxHealthSummary?.averageSNR.map { String(format: "Average %.1f dB", $0) } ?? "No SNR data yet")
                Button("View Raw Log") { showingRawLog = true }
            }
        }
    }
}

private struct RawLogView: View {
    let entries: [ParsedRxLogData]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(Array(entries.reversed().enumerated()), id: \.offset) { _, entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(entry.routeType.displayName) · \(entry.payloadType.displayName)").font(.caption.bold())
                    Text("SNR \(entry.snr.map { String(format: "%.1f", $0) } ?? "-") RSSI \(entry.rssi.map(String.init) ?? "-")")
                        .font(.caption2).foregroundStyle(.secondary)
                    Text(entry.rawPayload.hexString).font(.system(.caption2, design: .monospaced)).lineLimit(2)
                }
            }
            .navigationTitle("Raw RX Log")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        #if os(macOS)
        // See DeviceScannerView: a List-rooted sheet with no explicit size
        // can render with ~zero height on macOS instead of sizing itself
        // sensibly. Applying the same defensive fix here.
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }
}

private struct DebugConsoleView: View {
    let lines: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(.caption2, design: .monospaced))
                    }
                }
                .padding()
            }
            .navigationTitle("Debug Console")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }
}

/// See the call site in DiagnosticsView for why this is its own view.
private struct NetworkSnapshotSection: View {
    let diagnostics: DiagnosticsService

    var body: some View {
        if diagnostics.rxHealthSummary != nil || diagnostics.lastPingResult != nil || diagnostics.traceSignalTrend != nil || diagnostics.lastError != nil {
            Section("Network Snapshot", symbol: "chart.bar.xaxis", tint: .purple) {
                if let health = diagnostics.rxHealthSummary {
                    LabeledContent("Local RX Health", value: "\(health.score)/100 · \(health.label)")
                }
                if let ping = diagnostics.lastPingResult {
                    LabeledContent("Latest Ping", value: ping)
                }
                if let trend = diagnostics.traceSignalTrend {
                    LabeledContent("Recent Trace Signals", value: "\(trend.sampleCount) traces to \(trend.contactName)")
                    Text(trend.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(diagnostics.namedAnomalies) { anomaly in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(anomaly.title, systemImage: anomaly.category.systemImage)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.orange)
                        Text(anomaly.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(anomaly.remediation)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
                if let error = diagnostics.lastError {
                    LabeledContent("Last Diagnostic Error", value: error)
                        .foregroundStyle(Color.accessibleError)
                }
                Text("This summarizes packets and traces heard by this companion. It cannot prove mesh-wide coverage, forwarding, or a repeater route.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
