//
//  SpectrumChart.swift
//  SwiftMesh
//
//  The Spectrum screen's noise-floor/signal chart, drawn five ways. A
//  companion radio reports one noise floor and the last packet's RSSI per
//  sample (every ~10 s) — there's no frequency sweep — so every style plots
//  those same two series over time; they differ only in how they look.
//  Tapping or dragging on any style picks the nearest sample and shows its
//  reading, how far it sat above the noise floor, and how old it is.
//

import SwiftUI
import Charts

enum SpectrumChartStyle: String, CaseIterable, Identifiable {
    case modern, radioScreen, analyzer, waterfall, line

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .modern: "Modern"
        case .radioScreen: "Radio Screen"
        case .analyzer: "Analyzer"
        case .waterfall: "Waterfall"
        case .line: "Line Chart"
        }
    }
}

extension SpectrumMetrics {
    /// The sample closest in time to `date`.
    static func nearestSample(to date: Date, in samples: [RadioHistorySample]) -> RadioHistorySample? {
        samples.min { abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date)) }
    }

    struct WaterfallCell: Identifiable, Equatable {
        let rowStart: Date
        let levelLow: Double
        let count: Int
        var id: String { "\(rowStart.timeIntervalSince1970)-\(levelLow)" }
    }

    /// Bins every noise-floor and RSSI reading into (time row × dBm band)
    /// cells for the waterfall: rows of `rowSeconds`, bands of `bandDB`.
    static func waterfall(_ samples: [RadioHistorySample], rowSeconds: TimeInterval = 60, bandDB: Double = 5) -> [WaterfallCell] {
        var counts: [Date: [Double: Int]] = [:]
        for sample in samples {
            let row = Date(timeIntervalSince1970: (sample.timestamp.timeIntervalSince1970 / rowSeconds).rounded(.down) * rowSeconds)
            for level in [sample.noiseFloor, sample.rssi] {
                let band = (level / bandDB).rounded(.down) * bandDB
                counts[row, default: [:]][band, default: 0] += 1
            }
        }
        return counts.flatMap { row, bands in
            bands.map { WaterfallCell(rowStart: row, levelLow: $0.key, count: $0.value) }
        }
        .sorted { ($0.rowStart, $0.levelLow) < ($1.rowStart, $1.levelLow) }
    }
}

struct SpectrumChart: View {
    let samples: [RadioHistorySample]
    let style: SpectrumChartStyle
    var height: CGFloat = 180
    @State private var selectedDate: Date?

    private var selected: RadioHistorySample? {
        selectedDate.flatMap { SpectrumMetrics.nearestSample(to: $0, in: samples) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if samples.isEmpty {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.gray.opacity(0.08))
                    Text("No samples yet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("No samples available")
                }
                .frame(height: height)
                .accessibilityElement(children: .combine)
            } else {
                chart
                    .frame(height: height)
                    .accessibilityLabel("Noise floor and received signal strength over time")
                readout
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityHint(samples.isEmpty ? "Waiting for first reading" : "Tap or drag on the chart for a reading")
    }

    @ViewBuilder
    private var chart: some View {
        switch style {
        case .modern: modernChart
        case .radioScreen: radioScreenChart
        case .analyzer: analyzerChart
        case .waterfall: waterfallChart
        case .line: lineChart
        }
    }

    private var modernChart: some View {
        Chart {
            ForEach(samples) { sample in
                AreaMark(x: .value("Time", sample.timestamp), yStart: .value("Floor", floorBaseline), yEnd: .value("Noise floor", sample.noiseFloor))
                    .foregroundStyle(.linearGradient(colors: [.teal.opacity(0.5), .teal.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.catmullRom)
                PointMark(x: .value("Time", sample.timestamp), y: .value("dBm", sample.rssi))
                    .foregroundStyle(.orange)
                    .symbolSize(18)
            }
            selectionRule
        }
        .chartYScale(domain: yDomain)
        .chartYAxisLabel("dBm")
        .chartXSelection(value: $selectedDate)
    }

    /// Green phosphor on black, like a handheld radio's display.
    private var radioScreenChart: some View {
        Chart {
            ForEach(samples) { sample in
                LineMark(x: .value("Time", sample.timestamp), y: .value("Noise floor", sample.noiseFloor), series: .value("Series", "noise"))
                    .foregroundStyle(Color.green)
                    .interpolationMethod(.stepCenter)
                LineMark(x: .value("Time", sample.timestamp), y: .value("RSSI", sample.rssi), series: .value("Series", "rssi"))
                    .foregroundStyle(Color.green.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            selectionRule
        }
        .chartYScale(domain: yDomain)
        .chartXAxis {
            AxisMarks { _ in
                AxisGridLine().foregroundStyle(Color.green.opacity(0.2))
                AxisValueLabel().foregroundStyle(Color.green).font(.caption2.monospaced())
            }
        }
        .chartYAxis {
            AxisMarks { _ in
                AxisGridLine().foregroundStyle(Color.green.opacity(0.2))
                AxisValueLabel().foregroundStyle(Color.green).font(.caption2.monospaced())
            }
        }
        .chartXSelection(value: $selectedDate)
        .padding(8)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 8))
    }

    /// Each sample's signal as a bar rising from that moment's noise floor,
    /// so the bar's length is the signal margin.
    private var analyzerChart: some View {
        Chart {
            ForEach(samples) { sample in
                BarMark(x: .value("Time", sample.timestamp), yStart: .value("Noise floor", sample.noiseFloor), yEnd: .value("RSSI", max(sample.rssi, sample.noiseFloor)))
                    .foregroundStyle(marginColor(sample.rssi - sample.noiseFloor))
                RuleMark(xStart: .value("Time", sample.timestamp), xEnd: .value("Time", sample.timestamp.addingTimeInterval(8)), y: .value("Noise floor", sample.noiseFloor))
                    .foregroundStyle(.secondary)
            }
            selectionRule
        }
        .chartYScale(domain: yDomain)
        .chartYAxisLabel("dBm")
        .chartXSelection(value: $selectedDate)
    }

    /// Time runs down the chart (newest at top), level across it; brighter
    /// cells mean more readings at that level in that minute.
    private var waterfallChart: some View {
        let cells = SpectrumMetrics.waterfall(samples)
        let maxCount = max(cells.map(\.count).max() ?? 1, 1)
        // Rows are plotted as whole "minutes ago" from the newest row (a
        // plain number axis) — Date rows on a reversed scale left gaps.
        let newestRow = cells.map(\.rowStart).max() ?? .now
        func minutesAgo(_ date: Date) -> Double { (newestRow.timeIntervalSince(date) / 60).rounded() }
        let rowCount = max((cells.map { minutesAgo($0.rowStart) }.max() ?? 0) + 1, 1)
        let yMin = -rowCount
        return Chart(cells) { cell in
            let row = minutesAgo(cell.rowStart)
            let yStartVal = -row
            let yEndVal = -(row + 1)
            RectangleMark(
                xStart: .value("Level", cell.levelLow), xEnd: .value("Level", cell.levelLow + 5),
                yStart: .value("Minutes ago", yStartVal), yEnd: .value("Minutes ago", yEndVal)
            )
            .foregroundStyle(waterfallColor(Double(cell.count) / Double(maxCount)))
        }
        .chartXScale(domain: yDomain)
        .chartYScale(domain: ClosedRange(uncheckedBounds: (lower: yMin, upper: 0)))
        .chartXAxis {
            AxisMarks { _ in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.15))
                AxisValueLabel().foregroundStyle(Color.white)
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.15))
                AxisValueLabel {
                    if let minutes = value.as(Double.self) { Text("\(Int(minutes))m") }
                }
                .foregroundStyle(Color.white)
            }
        }
        .chartYSelection(value: Binding(
            get: { selectedDate.map { -minutesAgo($0) } },
            set: { selectedDate = $0.map { newestRow.addingTimeInterval($0 * 60 + 30) } }
        ))
        .padding(8)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 8))
    }

    private var lineChart: some View {
        Chart {
            ForEach(samples) { sample in
                LineMark(x: .value("Time", sample.timestamp), y: .value("dBm", sample.noiseFloor))
                    .foregroundStyle(by: .value("Metric", "Noise floor"))
                LineMark(x: .value("Time", sample.timestamp), y: .value("dBm", sample.rssi))
                    .foregroundStyle(by: .value("Metric", "Last RSSI"))
            }
            selectionRule
        }
        .chartYScale(domain: yDomain)
        .chartYAxisLabel("dBm")
        .chartLegend(position: .bottom)
        .chartXSelection(value: $selectedDate)
    }

    @ChartContentBuilder
    private var selectionRule: some ChartContent {
        if let selected {
            RuleMark(x: .value("Selected", selected.timestamp))
                .foregroundStyle(.secondary)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 2]))
                .accessibilityLabel("Selected time")
                .accessibilityValue("Selected time")
        }
    }

    @ViewBuilder
    private var readout: some View {
        if let selected {
            let margin = selected.rssi - selected.noiseFloor
            let marginAbs = Int(abs(margin))
            let marginPhrase = margin >= 0 ? "\(marginAbs) dB above noise" : "\(marginAbs) dB below noise"
            let valueString = "RSSI \(Int(selected.rssi)) dBm, \(marginPhrase), noise floor \(Int(selected.noiseFloor)) dBm, \(selected.timestamp.formatted(.relative(presentation: .numeric)))"
            HStack(spacing: 12) {
                Label("RSSI \(Int(selected.rssi)) dBm", systemImage: "antenna.radiowaves.left.and.right")
                Text(margin >= 0
                     ? "\(marginAbs) dB above noise (\(Int(selected.noiseFloor)) dBm)"
                     : "\(marginAbs) dB below noise (\(Int(selected.noiseFloor)) dBm)")
                Spacer()
                Text(selected.timestamp, format: .relative(presentation: .numeric))
                    .foregroundStyle(.secondary)
            }
            .font(.caption.monospacedDigit())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Selected reading")
            .accessibilityValue(valueString)
        } else {
            Text("Tap or drag on the chart for a reading.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Tap or drag on the chart for a reading")
        }
    }

    // MARK: - Scales and colors

    private var yDomain: ClosedRange<Double> {
        let values = samples.flatMap { [$0.noiseFloor, $0.rssi] }
        guard let minVal = values.min(), let maxVal = values.max() else {
            return -130 ... -60
        }
        let low = minVal - 5
        let high = max(maxVal + 5, low + 10)
        return low...high
    }

    private var floorBaseline: Double { yDomain.lowerBound }

    private func marginColor(_ margin: Double) -> Color {
        switch margin {
        case 15...: .green
        case 5..<15: .yellow
        default: .red
        }
    }

    private func waterfallColor(_ intensity: Double) -> Color {
        Color(hue: 0.66 - 0.66 * intensity, saturation: 0.9, brightness: 0.35 + 0.65 * intensity)
    }
}

#Preview("Spectrum styles") {
    let start = Date().addingTimeInterval(-30 * 60)
    let samples = (0..<180).map { index in
        let noise = -120 + 3 * sin(Double(index) / 9)
        return RadioHistorySample(
            timestamp: start.addingTimeInterval(Double(index) * 10),
            noiseFloor: noise.rounded(),
            rssi: (noise + 8 + 14 * abs(sin(Double(index) / 5))).rounded(),
            snr: 0
        )
    }
    return ScrollView {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(SpectrumChartStyle.allCases) { style in
                Text(style.title).font(.headline)
                SpectrumChart(samples: samples, style: style, height: 140)
            }
        }
        .padding()
    }
}
