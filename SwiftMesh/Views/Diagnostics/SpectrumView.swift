//
//  SpectrumView.swift
//  SwiftMesh
//
//  One screen for the state of the channel: noise floor over time, how far
//  received signals sit above it, how busy the channel is (packets per
//  minute, the node's airtime share), and the packets being heard right
//  now. Everything comes from the companion's own stats and RX log — it is
//  what this node hears, not a mesh-wide measurement.
//

import SwiftUI
import Charts
import MeshCore

/// The Spectrum screen's derived numbers, separate from the view for testing.
enum SpectrumMetrics {
    /// Packets received in the 60 seconds before `now`.
    static func packetsPerMinute(receiveTimes: [Date], now: Date) -> Int {
        receiveTimes.filter { now.timeIntervalSince($0) < 60 && $0 <= now }.count
    }

    struct MinuteBucket: Identifiable, Equatable {
        /// Minutes before now (0 = the last minute).
        let minutesAgo: Int
        let count: Int
        var id: Int { minutesAgo }
    }

    /// Packet counts per minute over the last `minutes`, oldest first.
    static func perMinute(receiveTimes: [Date], now: Date, minutes: Int) -> [MinuteBucket] {
        guard minutes > 0 else { return [] }
        var counts = Array(repeating: 0, count: minutes)
        for time in receiveTimes {
            let age = now.timeIntervalSince(time)
            guard age >= 0, age < Double(minutes) * 60 else { continue }
            counts[Int(age / 60)] += 1
        }
        return (0..<minutes).reversed().map { MinuteBucket(minutesAgo: $0, count: counts[$0]) }
    }

    /// Three nominal ten-second polling intervals. History remains available.
    static func isCurrent(sample: Date?, now: Date) -> Bool {
        guard let sample else { return false }
        return (0...30).contains(now.timeIntervalSince(sample))
    }

    /// How far the last received signal sat above the noise floor, in dB.
    static func signalMargin(lastRSSI: Int, noiseFloor: Int) -> Int {
        lastRSSI - noiseFloor
    }

    /// Share of the node's uptime spent transmitting and receiving, 0...1.
    static func airtimeShare(txSeconds: UInt32, rxSeconds: UInt32, uptimeSeconds: UInt32) -> Double? {
        guard uptimeSeconds > 0 else { return nil }
        return min(1, (Double(txSeconds) + Double(rxSeconds)) / Double(uptimeSeconds))
    }
}

struct SpectrumView: View {
    let diagnostics: DiagnosticsService
    @State private var startedMonitoring = false
    @AppStorage("spectrumChartStyle") private var styleRaw = SpectrumChartStyle.modern.rawValue
    @State private var showingFullScreen = false

    private var style: SpectrumChartStyle { SpectrumChartStyle(rawValue: styleRaw) ?? .modern }

    var body: some View {
        // TimelineView so packets-per-minute keeps counting down between
        // packets instead of only changing when one arrives.
        TimelineView(.periodic(from: .now, by: 5)) { context in
            List {
                Section {
                    SpectrumSummaryTiles(diagnostics: diagnostics, now: context.date)
                } footer: {
                    if let last = diagnostics.radioHistory.last,
                       diagnostics.radioStats == nil || !SpectrumMetrics.isCurrent(sample: last.timestamp, now: context.date) {
                        Text("Historical readings only. Last radio sample at \(last.timestamp, style: .time).")
                    } else {
                        Text("Signal margin compares the last RSSI with the noise floor. Airtime share is this radio’s TX and RX time since startup.")
                    }
                }
                Section {
                    if diagnostics.radioHistory.isEmpty {
                        Text("Waiting for a radio sample. Check the companion connection if this persists.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Style", selection: $styleRaw) {
                            ForEach(SpectrumChartStyle.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        .pickerStyle(.menu)
                        SpectrumChart(samples: diagnostics.radioHistory, style: style)
                    }
                } header: {
                    HStack {
                        Text("Noise Floor & Signal")
                        Spacer()
                        Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") {
                            showingFullScreen = true
                        }
                        .labelStyle(.iconOnly)
                        .disabled(diagnostics.radioHistory.isEmpty)
                    }
                }
                Section("Packets per Minute (last 15 min)") {
                    Chart(SpectrumMetrics.perMinute(receiveTimes: diagnostics.rxReceiveTimes, now: context.date, minutes: 15)) { bucket in
                        BarMark(x: .value("Minutes ago", -bucket.minutesAgo), y: .value("Packets", bucket.count))
                            .accessibilityLabel(bucket.minutesAgo == 0 ? Text("Last minute") : Text("\(bucket.minutesAgo) minutes ago"))
                            .accessibilityValue(Text("\(bucket.count) packets"))
                    }
                    .chartXAxis {
                        AxisMarks(values: [-14, -10, -5, 0]) { value in
                            AxisGridLine()
                            AxisValueLabel(anchor: value.as(Int.self) == 0 ? .topTrailing : .top) {
                                if let offset = value.as(Int.self) {
                                    if offset == 0 { Text("Now") } else { Text("\(-offset)") }
                                }
                            }
                        }
                    }
                    .chartXAxisLabel("minutes ago")
                    .frame(height: 140)
                    .accessibilityLabel("Packets heard per minute over the last 15 minutes")
                }
                Section("Live Traffic") {
                    let recent = Array(diagnostics.rxLog.suffix(30).reversed())
                    if recent.isEmpty {
                        Text("No packets heard yet.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(recent.enumerated()), id: \.offset) { _, packet in
                        trafficRow(packet)
                    }
                }
            }
        }
        .navigationTitle("Spectrum")
        #if os(iOS)
        .fullScreenCover(isPresented: $showingFullScreen) {
            SpectrumFullScreenView(diagnostics: diagnostics, styleRaw: $styleRaw)
        }
        #else
        .sheet(isPresented: $showingFullScreen) {
            SpectrumFullScreenView(diagnostics: diagnostics, styleRaw: $styleRaw)
                .frame(minWidth: 720, minHeight: 520)
        }
        #endif
        .onAppear {
            if !diagnostics.isMonitoringRadio {
                diagnostics.startRadioMonitoring()
                startedMonitoring = true
            }
        }
        .onDisappear {
            // Leave Live Monitor running if it was already on before.
            if startedMonitoring {
                diagnostics.stopRadioMonitoring()
                startedMonitoring = false
            }
        }
    }

    private func trafficRow(_ packet: ParsedRxLogData) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(packet.payloadType.displayName).font(.callout)
                Text("\(packet.routeType.displayName) · \(decodePathLen(packet.pathLength)?.hopCount ?? 0) hop(s)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if let snr = packet.snr {
                    Text("SNR \(snr, specifier: "%.1f")").font(.caption.monospacedDigit())
                }
                if let rssi = packet.rssi {
                    Text("RSSI \(rssi)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Full-screen spectrum: the chart large, swipe (iOS) or pick (macOS)
/// between styles, with the live readouts along the top.
private struct SpectrumFullScreenView: View {
    let diagnostics: DiagnosticsService
    @Binding var styleRaw: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 5)) { context in
                VStack(spacing: 12) {
                    SpectrumSummaryTiles(diagnostics: diagnostics, now: context.date)
                    #if os(iOS)
                    TabView(selection: $styleRaw) {
                        ForEach(SpectrumChartStyle.allCases) { style in
                            chartPage(style).tag(style.rawValue)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .always))
                    .indexViewStyle(.page(backgroundDisplayMode: .always))
                    #else
                    Picker("Style", selection: $styleRaw) {
                        ForEach(SpectrumChartStyle.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    chartPage(SpectrumChartStyle(rawValue: styleRaw) ?? .modern)
                    #endif
                }
                .padding()
            }
            .navigationTitle("Spectrum")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func chartPage(_ style: SpectrumChartStyle) -> some View {
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 8) {
                Text(style.title).font(.headline)
                SpectrumChart(samples: diagnostics.radioHistory, style: style, height: max(160, proxy.size.height - 90))
            }
        }
        .padding(.bottom, 30)
    }
}

/// Noise floor, signal margin, packets per minute and airtime share.
private struct SpectrumSummaryTiles: View {
    let diagnostics: DiagnosticsService
    let now: Date

    var body: some View {
        let current = SpectrumMetrics.isCurrent(sample: diagnostics.radioHistory.last?.timestamp, now: now)
        let radio = current ? diagnostics.radioStats : nil
        let perMinute = SpectrumMetrics.packetsPerMinute(receiveTimes: diagnostics.rxReceiveTimes, now: now)
        let airtime = radio.flatMap { radio in
            diagnostics.coreStats.flatMap {
                SpectrumMetrics.airtimeShare(txSeconds: radio.txAirtimeSeconds, rxSeconds: radio.rxAirtimeSeconds, uptimeSeconds: $0.uptimeSeconds)
            }
        }
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: 12) {
            tile("Noise Floor", value: radio.map { "\($0.noiseFloor) dBm" })
            tile("Signal Margin", value: radio.map { "\(SpectrumMetrics.signalMargin(lastRSSI: Int($0.lastRSSI), noiseFloor: Int($0.noiseFloor))) dB" })
            tile("Packets / min", value: "\(perMinute)")
            tile("Airtime Share", value: airtime.map { $0.formatted(.percent.precision(.fractionLength(1))) })
        }
        .padding(.vertical, 4)
    }

    private func tile(_ title: LocalizedStringKey, value: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value ?? "—").font(.title3.monospacedDigit().bold())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}
