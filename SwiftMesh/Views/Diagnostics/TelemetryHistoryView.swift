//
//  TelemetryHistoryView.swift
//  SwiftMesh
//
//  Charts of one node's recorded telemetry (see TelemetrySample): one chart
//  per measured series, over the last day, week or month.
//

import SwiftUI
import SwiftData
import Charts

struct TelemetryHistoryView: View {
    let title: String
    @Query private var samples: [TelemetrySample]
    @State private var range: TelemetryHistoryRange = .day

    init(title: String, deviceProfileID: String, nodeKeyPrefixHex: String) {
        self.title = title
        let key = String(nodeKeyPrefixHex.prefix(12)).lowercased()
        _samples = Query(
            filter: #Predicate<TelemetrySample> { $0.deviceProfileID == deviceProfileID && $0.nodeKeyPrefixHex == key },
            sort: \.timestamp
        )
    }

    private var visibleSamples: [TelemetrySample] {
        TelemetryHistoryStore.visible(samples, duration: range.duration, now: .now)
    }

    /// Series in a stable order: battery and noise first, then sensors.
    private var series: [(name: String, unit: String, samples: [TelemetrySample])] {
        Dictionary(grouping: visibleSamples, by: \.seriesName)
            .map { (name: $0.key, unit: $0.value.first?.unit ?? "", samples: $0.value) }
            .sorted { lhs, rhs in
                let order = [String(localized: "Battery"), String(localized: "Noise Floor")]
                let l = order.firstIndex(of: lhs.name) ?? order.count, r = order.firstIndex(of: rhs.name) ?? order.count
                return l == r ? lhs.name < rhs.name : l < r
            }
    }

    var body: some View {
        let entries = series
        List {
            Section {
                Picker("Range", selection: $range) {
                    ForEach(TelemetryHistoryRange.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Recorded each time this node replies with telemetry or status, kept for 30 days on this device.")
            }
            if entries.isEmpty {
                ContentUnavailableView("No readings yet", systemImage: "chart.xyaxis.line",
                                       description: Text("Request telemetry or status from this node to start its history."))
            }
            ForEach(entries, id: \.name) { entry in
                Section(entry.unit.isEmpty ? entry.name : "\(entry.name) (\(entry.unit))") {
                    if let latest = entry.samples.last {
                        LabeledContent("Latest", value: latest.timestamp.formatted(date: .abbreviated, time: .standard))
                        LabeledContent("Samples", value: entry.samples.count.formatted())
                    }
                    TelemetrySeriesChart(samples: entry.samples, unit: entry.unit)
                }
            }
        }
        .navigationTitle("\(title) History")
    }
}

enum TelemetryHistoryRange: String, CaseIterable, Identifiable {
    case day, week, month
    var id: String { rawValue }
    var title: LocalizedStringResource {
        switch self {
        case .day: "24 Hours"
        case .week: "7 Days"
        case .month: "30 Days"
        }
    }
    var duration: TimeInterval {
        switch self {
        case .day: 24 * 3600
        case .week: 7 * 24 * 3600
        case .month: 30 * 24 * 3600
        }
    }
}

private struct TelemetrySeriesChart: View {
    let samples: [TelemetrySample]
    let unit: String
    @State private var selectedDate: Date?

    private var selected: TelemetrySample? {
        guard let selectedDate else { return nil }
        return samples.min { abs($0.timestamp.timeIntervalSince(selectedDate)) < abs($1.timestamp.timeIntervalSince(selectedDate)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                ForEach(samples, id: \.persistentModelID) { sample in
                    LineMark(x: .value("Time", sample.timestamp), y: .value("Value", sample.value))
                        .interpolationMethod(.monotone)
                    if samples.count < 40 {
                        PointMark(x: .value("Time", sample.timestamp), y: .value("Value", sample.value))
                            .symbolSize(16)
                    }
                }
                if let selected {
                    RuleMark(x: .value("Selected", selected.timestamp))
                        .foregroundStyle(.secondary)
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXSelection(value: $selectedDate)
            .frame(height: 150)
            if let selected {
                HStack {
                    Text("\(selected.value.formatted(.number.precision(.fractionLength(0...2)))) \(unit)")
                        .font(.caption.monospacedDigit().bold())
                    Spacer()
                    Text(selected.timestamp, format: .dateTime.month().day().hour().minute())
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if let last = samples.last {
                Text("Latest \(last.value.formatted(.number.precision(.fractionLength(0...2)))) \(unit) · \(last.timestamp, format: .relative(presentation: .named))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
