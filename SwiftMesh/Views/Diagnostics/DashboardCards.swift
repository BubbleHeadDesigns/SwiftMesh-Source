//
//  DashboardCards.swift
//  SwiftMesh
//
//  The radio at a glance at the top of Diagnostics > Dashboard: the Mesh
//  Radar (who's around you, and a pulse for every packet heard), tappable
//  status cards with small trend graphs that open the screen behind each
//  one, and a row of quick actions. Its own view
//  (like RadioHistoryChart) so its data refreshing doesn't re-render the
//  rest of the Diagnostics form.
//

import SwiftUI
import SwiftData
import CoreLocation
import Charts
import MeshCore

/// Card values, separate from the view for testing.
enum DashboardMetrics {
    /// See `BatteryEstimate` (shared with the Live Activity).
    static func batteryPercent(millivolts: Int) -> Int {
        BatteryEstimate.percent(millivolts: millivolts)
    }

    static func heardRecently(_ lastHeard: [Date], now: Date, within: TimeInterval = 24 * 3600) -> Int {
        lastHeard.filter { now.timeIntervalSince($0) <= within }.count
    }

    /// Packets heard in each of the last `minutes` minutes, oldest first.
    static func packetsPerMinute(_ times: [Date], now: Date, minutes: Int = 15) -> [Int] {
        var counts = Array(repeating: 0, count: minutes)
        for time in times {
            let minutesAgo = Int(now.timeIntervalSince(time) / 60)
            guard minutesAgo >= 0, minutesAgo < minutes else { continue }
            counts[minutes - 1 - minutesAgo] += 1
        }
        return counts
    }
}

/// Screens the Dashboard pushes inside Diagnostics' own navigation stack.
enum DashboardDestination: Hashable, Identifiable {
    case discovery, spectrum, wardrive
    var id: Self { self }
}

struct DashboardCards: View {
    let connection: DeviceConnection
    let services: DeviceServices
    let contacts: [PersistedContact]
    /// Pushes a screen in Diagnostics' navigation stack.
    let open: (DashboardDestination) -> Void
    /// Switches Diagnostics to its Tools group (Trace Path lives there).
    let showTools: () -> Void

    @Environment(\.modelContext) private var modelContext
    private var location: LocationManager { LocationManager.shared }
    private var diagnostics: DiagnosticsService { services.diagnostics }
    private let actionToast = ActionToastCenter.shared
    @State private var lastSelfTelemetryAt: Date = .distantPast
    @Environment(\.scenePhase) private var scenePhase
    /// The two store lookups the cards used to make on every render
    /// (recent chats, radio temperature), now refreshed on the 30 s tick
    /// and when a message or channel is saved.
    @State private var cachedRecentChats: [RecentChat] = []
    @State private var cachedTemperature: Double?
    @State private var messageRevision = 0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(spacing: 10) {
                radarCard(now: context.date)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: cardColumns), spacing: 10) {
                    batteryCard
                    signalCard
                    radioCard
                    gpsCard
                    nodesCard(now: context.date)
                    chatsCard(now: context.date)
                }
                quickActions
                    .padding(.top, 6)
            }
            .task(id: "\(Int(context.date.timeIntervalSinceReferenceDate))-\(messageRevision)") {
                cachedRecentChats = recentChats
                cachedTemperature = connection.selfInfo.flatMap { radioTemperature(selfKey: $0.publicKey) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { note in
            if note.touchesSavedEntities(["PersistedMessage", "PersistedChannel", "TelemetrySample"]) {
                messageRevision &+= 1
            }
        }
        .padding(.vertical, 4)
        // Battery and signal come from the node's stats, which used to need
        // a tap on Refresh Stats. Fetch them while the dashboard is open,
        // once a minute, unless something else just did.
        // Only in the foreground: the app stays running in the background
        // for Bluetooth, and these queries kept waking the radio there.
        .task(id: connection.state == .connected && scenePhase == .active) {
            guard connection.state == .connected, scenePhase == .active else { return }
            while !Task.isCancelled {
                if diagnostics.statsUpdatedAt.map({ Date.now.timeIntervalSince($0) >= 55 }) ?? true {
                    await diagnostics.refreshStats()
                }
                // Self telemetry is a local query (no airtime); every ten
                // minutes keeps the Radio card's temperature and the node's
                // telemetry history current. The reply is recorded by
                // TelemetryHistoryStore like any other.
                if Date.now.timeIntervalSince(lastSelfTelemetryAt) >= 600 {
                    lastSelfTelemetryAt = .now
                    _ = await services.nodeConfig.getSelfTelemetry()
                }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    // MARK: - Today

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// The radar is the Dashboard's centrepiece; give it room on iPad, Mac
    /// and the unfolded iPhone Duo.
    private var radarSize: CGFloat {
        horizontalSizeClass == .regular ? 280 : 168
    }

    /// Three columns of status cards on wide screens, so all six fit in two
    /// rows beside the radar card instead of three tall rows.
    private var cardColumns: Int {
        horizontalSizeClass == .regular ? 3 : 2
    }

    private var here: CLLocationCoordinate2D? {
        if let phone = location.currentLocation { return phone }
        guard let info = connection.selfInfo, info.latitude != 0 || info.longitude != 0 else { return nil }
        return CLLocationCoordinate2D(latitude: info.latitude, longitude: info.longitude)
    }

    /// SwiftMesh's own centrepiece: who's around you, plotted by bearing
    /// and distance, with a pulse for each packet heard. Node, status and
    /// health on the left; date and sunrise/sunset along the bottom.
    private func radarCard(now: Date) -> some View {
        let plot = here.map { here in
            MeshRadar.plot(
                here: here,
                nodes: contacts.filter { !$0.advertisedName.hasPrefix("#") }.map {
                    MeshRadar.Node(id: $0.id, latitude: $0.latitude, longitude: $0.longitude,
                                   typeRawValue: $0.typeRawValue, lastHeard: $0.lastAdvertisement)
                },
                now: now
            )
        }
        return Button { WorkspaceNavigation.show(.map) } label: {
            VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Mesh Radar")
                        .font(.caption.bold())
                        .textCase(.uppercase)
                        .foregroundStyle(.secondary)
                    Text(connection.displayName)
                        .font(.title2.bold())
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                    HStack(spacing: 5) {
                        Circle().fill(connectionColor).frame(width: 8, height: 8)
                        Text(connectionLabel).font(.subheadline)
                    }
                    if connection.state == .connected {
                        RXHealthGauge(diagnostics: diagnostics)
                    }
                    Spacer(minLength: 0)
                    radarLegend(plot)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                RadarPulse(plot: plot, diagnostics: diagnostics)
                    .frame(width: radarSize, height: radarSize)
                    .overlay(alignment: .bottomTrailing) {
                        if let plot {
                            Text(GeoMath.formattedDistance(plot.rangeMeters))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
            }
            // Its own row: as an overlay along the bottom it ran under the
            // radar, putting the sunset time on a ring line beside the
            // range label.
            sunLine(now: now)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(.white)
            // The hero card is always dark, so secondary text and the
            // gauges pick their dark-mode colours on it.
            .environment(\.colorScheme, .dark)
            .background { heroBackground }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(radarAccessibilityLabel(plot))
        .accessibilityHint("Opens the Map")
    }

    /// The hero card: the accent deepening to night blue, with a soft glow
    /// behind the radar.
    private var heroBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        return shape
            .fill(LinearGradient(colors: [Color.accentColor, Color(red: 0.04, green: 0.13, blue: 0.24)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(alignment: .trailing) {
                Circle()
                    .fill(RadialGradient(colors: [.white.opacity(0.22), .clear], center: .center, startRadius: 0, endRadius: radarSize * 0.7))
                    .frame(width: radarSize * 1.4, height: radarSize * 1.4)
                    .offset(x: radarSize * 0.2)
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.15), lineWidth: 1) }
            .shadow(color: Color.accentColor.opacity(0.35), radius: 12, y: 6)
    }

    /// Whole-phrase keys per kind so each language can word (and plural) the
    /// count its own way; "\(count) \(label)" with an English label didn't translate.
    private func radarLegendLabel(_ kind: MeshRadar.Kind, count: Int) -> Text {
        switch kind {
        case .repeater: Text("\(count) Repeaters")
        case .companion: Text("\(count) Companions")
        case .room: Text("\(count) Rooms")
        }
    }

    private func radarLegend(_ plot: MeshRadar.Plot?) -> some View {
        let blips = plot?.blips ?? []
        return VStack(alignment: .leading, spacing: 2) {
            ForEach([MeshRadar.Kind.repeater, .companion, .room], id: \.self) { kind in
                let count = blips.filter { $0.kind == kind }.count
                if count > 0 {
                    HStack(spacing: 4) {
                        Circle().fill(kind.color).frame(width: 6, height: 6)
                        radarLegendLabel(kind, count: count)
                    }
                }
            }
            if plot == nil {
                Text("No position yet").foregroundStyle(.secondary)
            }
        }
        .font(.caption2)
    }

    private func radarAccessibilityLabel(_ plot: MeshRadar.Plot?) -> String {
        let count = plot?.blips.count ?? 0
        return String(localized: "Mesh radar. \(connection.displayName), \(connectionLabel). \(count) located nodes heard in the last day.")
    }

    @ViewBuilder
    private func sunLine(now: Date) -> some View {
        HStack(spacing: 12) {
            Text(now, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                .fontWeight(.semibold)
            if let here {
                let sun = SunTimes.times(on: now, latitude: here.latitude, longitude: here.longitude)
                if let sunrise = sun.sunrise, let sunset = sun.sunset {
                    Label { Text(sunrise, style: .time) } icon: {
                        Image(systemName: "sunrise.fill").symbolRenderingMode(.multicolor)
                    }
                    Label { Text(sunset, style: .time) } icon: {
                        Image(systemName: "sunset.fill").symbolRenderingMode(.multicolor)
                    }
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var connectionLabel: String {
        switch connection.state {
        case .connected: String(localized: "Connected")
        case .connecting: String(localized: "Connecting")
        case .reconnecting: String(localized: "Reconnecting")
        case .disconnected: String(localized: "Disconnected")
        case .failed: String(localized: "Failed")
        }
    }

    private var connectionColor: Color {
        switch connection.state {
        case .connected: .green
        case .connecting, .reconnecting: .orange
        case .disconnected: .gray
        case .failed: .red
        }
    }

    // MARK: - Status cards

    private var batteryCard: some View {
        let millivolts = diagnostics.battery.map { Int($0.level) } ?? connection.batteryInfo.map { Int($0.level) }
        let percent = millivolts.map(DashboardMetrics.batteryPercent)
        return card("Battery", systemImage: batterySymbol(percent), tint: percent.map { $0 < 20 ? .red : .green } ?? .gray,
                    action: { WorkspaceNavigation.show(.device) }) {
            if let millivolts, let percent {
                HStack(spacing: 10) {
                    Gauge(value: Double(percent), in: 0...100) {
                        Image(systemName: "bolt.fill")
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(percent < 20 ? .red : percent < 50 ? .orange : .green)
                    .frame(width: 58, height: 58)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("≈\(percent)%").font(.title2.bold())
                            .contentTransition(.numericText(value: Double(percent)))
                            .animation(.snappy, value: percent)
                        Text(String(format: "%.2f V", Double(millivolts) / 1000)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("—").font(.title2.bold())
                Text(connection.state == .connected ? "Fetching…" : "Not connected").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func batterySymbol(_ percent: Int?) -> String {
        switch percent ?? 0 {
        case 88...: "battery.100percent"
        case 63..<88: "battery.75percent"
        case 38..<63: "battery.50percent"
        case 13..<38: "battery.25percent"
        default: "battery.0percent"
        }
    }

    private var signalCard: some View {
        card("Signal", systemImage: "waveform", tint: .orange, action: { open(.spectrum) }) {
            if let radio = diagnostics.radioStats {
                HStack(spacing: 10) {
                    // -130 dBm (the edge of LoRa reception) to -40 (very close).
                    Gauge(value: Double(min(max(Int(radio.lastRSSI), -130), -40)), in: -130 ... -40) {
                        Image(systemName: "waveform")
                    } currentValueLabel: {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                    }
                    .gaugeStyle(.accessoryCircular)
                    .tint(Gradient(colors: [.red, .orange, .yellow, .green]))
                    .frame(width: 58, height: 58)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(radio.lastRSSI)").font(.title2.bold().monospacedDigit())
                            .contentTransition(.numericText(value: Double(radio.lastRSSI)))
                            .animation(.snappy, value: radio.lastRSSI)
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Text("dBm").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("SNR \(radio.lastSNR, specifier: "%.1f") · Noise \(radio.noiseFloor)")
                    .font(.caption).foregroundStyle(.secondary)
                rssiSparkline
            } else {
                Text("—").font(.title2.bold())
                Text("Last packet RSSI and SNR").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var radioCard: some View {
        card("Radio", systemImage: "dot.radiowaves.left.and.right", tint: .blue, action: { WorkspaceNavigation.show(.device) }) {
            if let info = connection.selfInfo {
                Text(String(format: "%.3f", info.radioFrequency)).font(.title2.bold().monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text("MHz · SF\(info.radioSpreadingFactor) · \(info.radioBandwidth, specifier: "%g") kHz")
                    .font(.caption).foregroundStyle(.secondary)
                let details = [
                    diagnostics.coreStats.map { String(localized: "Up \(Duration.seconds(Int($0.uptimeSeconds)).formatted(.units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 2)))") },
                    cachedTemperature.map { String(localized: "\($0, specifier: "%.1f") °C") },
                ].compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("—").font(.title2.bold())
                Text("Not connected").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The newest temperature in this node's own telemetry history, if its
    /// board reports one (many don't) and it's under an hour old.
    private func radioTemperature(selfKey: Data) -> Double? {
        let key = selfKey.prefix(6).hexString
        let profileID = connection.profileID
        let since = Date.now.addingTimeInterval(-3600)
        var descriptor = FetchDescriptor<TelemetrySample>(
            predicate: #Predicate { $0.deviceProfileID == profileID && $0.nodeKeyPrefixHex == key && $0.unit == "°C" && $0.timestamp > since },
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first?.value
    }

    private var gpsCard: some View {
        card("GPS", systemImage: "location.fill", tint: .green, action: { WorkspaceNavigation.show(.map) }) {
            if let here = location.currentLocation {
                Text(String(format: "%.4f, %.4f", here.latitude, here.longitude))
                    .font(.callout.bold().monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.6)
                if let accuracy = location.currentHorizontalAccuracy, accuracy >= 0 {
                    Text("Phone ±\(Int(accuracy)) m").font(.caption).foregroundStyle(.secondary)
                }
            } else if let info = connection.selfInfo, info.latitude != 0 || info.longitude != 0 {
                Text(String(format: "%.4f, %.4f", info.latitude, info.longitude))
                    .font(.callout.bold().monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text("Node position").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("No fix").font(.title3.bold())
            }
        }
    }

    private func nodesCard(now: Date) -> some View {
        let nodes = contacts.filter { !$0.advertisedName.hasPrefix("#") }
        let heard = nodes.map(\.lastAdvertisement)
        let lastHour = DashboardMetrics.heardRecently(heard, now: now, within: 3600)
        let latest = nodes.max { $0.lastAdvertisement < $1.lastAdvertisement }
        return card("Nodes", systemImage: "point.3.connected.trianglepath.dotted", tint: .teal,
                    action: { WorkspaceNavigation.show(.contacts) }) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(nodes.count)").font(.title2.bold())
                    .contentTransition(.numericText(value: Double(nodes.count)))
                    .animation(.snappy, value: nodes.count)
                if lastHour > 0 {
                    Text("\(lastHour) in 1 h").font(.caption.bold()).foregroundStyle(.teal)
                }
            }
            if let latest {
                Text("Last: \(latest.advertisedName)")
                    .font(.caption).lineLimit(1)
                Text(lastHeardDetail(latest, now: now))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            PacketRateBars(diagnostics: diagnostics, now: now)
        }
    }

    /// RSSI over the samples taken so far (one a minute while the dashboard
    /// is open); hidden until there are two.
    @ViewBuilder
    private var rssiSparkline: some View {
        let samples = diagnostics.radioHistory.suffix(30)
        if samples.count >= 2 {
            let floor = (samples.map(\.rssi).min() ?? -130) - 2
            Chart(Array(samples.enumerated()), id: \.offset) { index, sample in
                AreaMark(x: .value("Sample", index), yStart: .value("Floor", floor), yEnd: .value("RSSI", sample.rssi))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(.linearGradient(colors: [.orange.opacity(0.35), .orange.opacity(0)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Sample", index), y: .value("RSSI", sample.rssi))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(.orange)
                    .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round))
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartYScale(domain: .automatic(includesZero: false))
            .frame(height: 26)
            .padding(.top, 2)
            .accessibilityHidden(true)
        }
    }

    /// Packets heard per minute over the last 15 minutes. Its own view, like
    /// RXHealthGauge and RadarPulse: these read values that change on every
    /// packet, and reading them in DashboardCards' body re-rendered every
    /// card (with its store lookups) per packet.
    private struct PacketRateBars: View {
        let diagnostics: DiagnosticsService
        let now: Date

        var body: some View {
        let counts = DashboardMetrics.packetsPerMinute(diagnostics.rxReceiveTimes, now: now)
        let peak = max(counts.max() ?? 0, 1)
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(counts.enumerated()), id: \.offset) { _, count in
                Capsule()
                    .fill(Color.teal.opacity(count == 0 ? 0.2 : 0.85))
                    .frame(height: max(2, 20 * CGFloat(count) / CGFloat(peak)))
            }
        }
        .frame(height: 20, alignment: .bottom)
        .padding(.top, 2)
        .accessibilityElement()
        .accessibilityLabel("\(counts.reduce(0, +)) packets heard in the last 15 minutes")
        }
    }

    private struct RXHealthGauge: View {
        let diagnostics: DiagnosticsService

        var body: some View {
            if let health = diagnostics.rxHealthSummary {
                Gauge(value: Double(health.score), in: 0...100) {
                    Text("RX")
                } currentValueLabel: {
                    Text("\(health.score)")
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(health.score >= 70 ? .green : health.score >= 40 ? .orange : .red)
                .accessibilityLabel("RX health \(health.score) of 100")
            }
        }
    }

    private struct RadarPulse: View {
        let plot: MeshRadar.Plot?
        let diagnostics: DiagnosticsService

        var body: some View {
            MeshRadarView(plot: plot, pulseCount: diagnostics.rxPacketCount, accent: .white)
        }
    }

    /// "4 min · 12 km NE" — how long ago, and where from here if both
    /// positions are known.
    private func lastHeardDetail(_ contact: PersistedContact, now: Date) -> String {
        let age = Duration.seconds(max(0, now.timeIntervalSince(contact.lastAdvertisement)))
            .formatted(.units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 1))
        guard let here, contact.hasLocation else { return age }
        let there = CLLocationCoordinate2D(latitude: contact.latitude, longitude: contact.longitude)
        let distance = GeoMath.formattedDistance(GeoMath.distanceMeters(here, there))
        let direction = GeoMath.formattedBearing(GeoMath.bearingDegrees(here, there))
            .split(separator: " ").last.map(String.init) ?? ""
        return "\(age) · \(distance) \(direction)"
    }

    private struct RecentChat: Identifiable {
        let id: String
        let title: String
        let preview: String
        let date: Date
    }

    /// The two most recently active conversations.
    private var recentChats: [RecentChat] {
        let profileID = connection.profileID
        var descriptor = FetchDescriptor<PersistedMessage>(
            predicate: #Predicate { $0.deviceProfileID == profileID && $0.isDeletedLocally == false },
            // Receive time, like the Chats list: a sender's clock can be
            // wrong, which put old posts on top.
            sortBy: [SortDescriptor(\.receivedAt, order: .reverse)]
        )
        descriptor.fetchLimit = 60
        let messages = (try? modelContext.fetch(descriptor)) ?? []
        var seen = Set<String>()
        var latestByThread: [PersistedMessage] = []
        for message in messages where !seen.contains(message.threadID) {
            seen.insert(message.threadID)
            latestByThread.append(message)
            if latestByThread.count == 2 { break }
        }
        let channels = (try? modelContext.fetch(FetchDescriptor<PersistedChannel>(
            predicate: #Predicate { $0.deviceProfileID == profileID }
        ))) ?? []
        return latestByThread.map { message in
            let title: String
            switch message.kind {
            case .channel:
                title = channels.first { $0.index == message.channelIndex }?.name ?? String(localized: "Channel")
            case .direct, .room:
                let key = message.peerPublicKeyHex?.lowercased() ?? ""
                title = contacts.first { $0.publicKeyHex.lowercased() == key }?.advertisedName ?? String(key.prefix(8))
            }
            return RecentChat(
                id: message.threadID,
                title: title,
                preview: message.imageData != nil ? String(localized: "📷 Photo") : message.text,
                date: message.receivedAt
            )
        }
    }

    private func chatsCard(now: Date) -> some View {
        let chats = cachedRecentChats
        return VStack(alignment: .leading, spacing: 6) {
            Button { WorkspaceNavigation.show(.chats) } label: {
                cardHeader("Chats", systemImage: "bubble.left.and.bubble.right.fill", tint: .indigo)
            }
            .buttonStyle(.plain)
            if chats.isEmpty {
                Text("No messages yet").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(chats) { chat in
                Button {
                    WorkspaceNavigation.openThread(chat.id, deviceProfileID: connection.profileID)
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack {
                            Text(chat.title).font(.caption.bold()).foregroundStyle(Color.accentColor).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(Duration.seconds(max(0, now.timeIntervalSince(chat.date)))
                                .formatted(.units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 1)))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Text(chat.preview).font(.caption).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens this chat")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .dashboardCardBackground(tint: .indigo)
    }

    // MARK: - Quick actions

    /// A row of round buttons — scrolls sideways if it doesn't fit.
    /// One row that scrolls sideways on a phone; on a wide screen all six
    /// fit, so they're spread evenly across it instead.
    @ViewBuilder
    private var quickActions: some View {
        if horizontalSizeClass == .regular {
            HStack(alignment: .top, spacing: 14) { quickActionButtons }
                .padding(.vertical, 4)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) { quickActionButtons }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder
    private var quickActionButtons: some View {
        actionButton("Discover", systemImage: "dot.radiowaves.up.forward", color: .purple) {
            open(.discovery)
        }
        actionButton("Advert", systemImage: "megaphone.fill", color: .blue) {
            Task {
                let sent = await DeviceHub.sendForegroundAdvertisement(flood: true)
                actionToast.show(sent ? "Advert sent" : "Couldn't send the advert — check the connection")
            }
        }
        actionButton("Trace", systemImage: "point.topleft.down.to.point.bottomright.curvepath", color: .orange) {
            showTools()
        }
        actionButton("Traffic", systemImage: "point.3.filled.connected.trianglepath.dotted", color: .teal) {
            UserDefaults.standard.set(true, forKey: "showLiveTrafficOverlay")
            WorkspaceNavigation.show(.map)
        }
        actionButton("Spectrum", systemImage: "waveform.path.ecg", color: .pink) {
            open(.spectrum)
        }
        actionButton("Wardrive", systemImage: "car.fill", color: .green) {
            open(.wardrive)
        }
    }

    private func actionButton(
        _ title: LocalizedStringKey,
        systemImage: String,
        color: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 52, height: 52)
                    .modifier(RoundActionBackground(color: color))
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 60)
            .frame(maxWidth: horizontalSizeClass == .regular ? .infinity : nil)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Building blocks

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
    }

    private func cardHeader(_ title: LocalizedStringKey, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(
                    LinearGradient(colors: [tint.opacity(0.8), tint], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
            Text(title)
                .textCase(.uppercase)
                .foregroundStyle(tint)
            Spacer(minLength: 0)
            chevron
        }
        .font(.caption.bold())
    }

    private func card<Content: View>(
        _ title: LocalizedStringKey,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                cardHeader(title, systemImage: systemImage, tint: tint)
                    .padding(.bottom, 2)
                content()
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
            .dashboardCardBackground(tint: tint)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    /// The Dashboard's card look: a wash of the card's colour from the top
    /// corner over a raised fill, outlined and lit in the same colour. Over
    /// a custom Dashboard background the fill becomes a translucent material.
    func dashboardCardBackground(tint: Color) -> some View {
        modifier(DashboardCardBackground(tint: tint))
    }
}

private struct DashboardCardBackground: ViewModifier {
    let tint: Color
    @Environment(\.dashboardCardsTranslucent) private var translucent

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return content
            .background {
                if translucent {
                    shape.fill(.regularMaterial)
                } else {
                    shape.fill(.background.secondary)
                }
                shape.fill(LinearGradient(colors: [tint.opacity(0.3), tint.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay { shape.strokeBorder(tint.opacity(0.35), lineWidth: 1) }
            .shadow(color: tint.opacity(0.18), radius: 6, y: 3)
    }
}

/// Glass circle for a quick action on iOS and macOS 26 and later; a tinted
/// circle with an outline before that.
private struct RoundActionBackground: ViewModifier {
    let color: Color

    func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *) {
            content.glassEffect(.regular.tint(color.opacity(0.18)).interactive(), in: Circle())
        } else {
            content
                .background(color.opacity(0.14), in: Circle())
                .overlay { Circle().strokeBorder(color.opacity(0.35), lineWidth: 1) }
        }
    }
}
