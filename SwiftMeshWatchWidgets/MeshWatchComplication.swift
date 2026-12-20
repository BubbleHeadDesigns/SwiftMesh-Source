//
//  MeshWatchComplication.swift
//  SwiftMeshWatchWidgets
//
//  A watch face complication showing connection state and total unread
//  count. Reads WatchStatusSnapshotStore rather than talking to
//  WatchConnectivity directly — this extension is a separate, short-lived
//  process with no live session of its own (same reasoning as the iOS
//  Home Screen widget reading WidgetSnapshotStore). SwiftMeshWatch keeps
//  the snapshot fresh and calls WidgetCenter.shared.reloadAllTimelines()
//  whenever a new status arrives from the phone.
//

import WidgetKit
import SwiftUI
import RelevanceKit

struct MeshWatchStatusEntry: TimelineEntry {
    let date: Date
    let status: WatchStatusSummary?
}

struct MeshWatchStatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> MeshWatchStatusEntry {
        MeshWatchStatusEntry(
            date: .now,
            status: WatchStatusSummary(isConnected: true, deviceDisplayName: "SwiftMesh", totalUnreadCount: 2, updatedAt: .now)
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (MeshWatchStatusEntry) -> Void) {
        completion(MeshWatchStatusEntry(date: .now, status: WatchStatusSnapshotStore.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MeshWatchStatusEntry>) -> Void) {
        let status = WatchStatusSnapshotStore.load()
        var entries = [MeshWatchStatusEntry(date: .now, status: status)]
        // Flip to "not connected" when the status goes stale rather than
        // showing "Connected" from a phone app that stopped updating.
        if let status, status.isConnected {
            let staleAt = status.updatedAt.addingTimeInterval(WatchStatusSummary.staleAfter + 1)
            if staleAt > .now { entries.append(MeshWatchStatusEntry(date: staleAt, status: status)) }
        }
        // SwiftMeshWatch reloads this timeline directly whenever a fresh
        // status arrives over WatchConnectivity — this fallback refresh
        // just guards against that never firing (e.g. the Watch app hasn't
        // launched since the last reboot).
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 30, to: .now) ?? .now.addingTimeInterval(1800)
        completion(Timeline(entries: entries, policy: .after(nextRefresh)))
    }

    /// Smart Stack clue: worth surfacing for the next half hour while there
    /// are unread messages, and not otherwise.
    @available(watchOS 26.0, *)
    func relevance() async -> WidgetRelevance<Void> {
        guard let status = WatchStatusSnapshotStore.load(), status.totalUnreadCount > 0, !status.isStale() else {
            if let status = WatchStatusSnapshotStore.load(), !status.isConnected, !status.isStale() {
                let window = DateInterval(start: .now, duration: 10 * 60)
                return WidgetRelevance([WidgetRelevanceAttribute(context: .date(interval: window, kind: .scheduled))])
            }
            return WidgetRelevance([])
        }
        let window = DateInterval(start: .now, duration: 30 * 60)
        return WidgetRelevance([WidgetRelevanceAttribute(context: .date(interval: window, kind: .scheduled))])
    }
}

struct MeshWatchComplicationEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MeshWatchStatusEntry

    var body: some View {
        switch family {
        case .accessoryRectangular:
            rectangularView
        case .accessoryInline:
            inlineView
        case .accessoryCorner:
            cornerView
        default:
            circularView
        }
    }

    private var isConnected: Bool {
        guard let status = entry.status else { return false }
        return status.isConnected && !status.isStale(at: entry.date)
    }

    private var statusColor: Color {
        isConnected ? .green : .gray
    }

    private var statusLine: String {
        guard let status = entry.status else { return String(localized: "Not connected") }
        if !isConnected { return String(localized: "Not connected") }
        return status.totalUnreadCount > 0 ? String(localized: "\(status.totalUnreadCount) unread") : String(localized: "Connected")
    }

    @ViewBuilder
    private var circularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 2) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(statusColor)
                if let unread = entry.status?.totalUnreadCount, unread > 0 {
                    Text("\(unread)").font(.caption2.bold())
                }
            }
        }
    }

    @ViewBuilder
    private var rectangularView: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(statusColor)
                Text(entry.status?.deviceDisplayName ?? "SwiftMesh")
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isConnected, let percent = entry.status?.batteryPercent {
                    Text("\(percent)%").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Text(statusLine).font(.caption).foregroundStyle(.secondary)
            if isConnected, let sender = entry.status?.lastSender {
                Text("From \(sender)")
                    .font(.caption2)
                    .lineLimit(1)
                    .privacySensitive()
            }
        }
    }

    @ViewBuilder
    private var inlineView: some View {
        Text("\(Image(systemName: "antenna.radiowaves.left.and.right")) \(statusLine)")
    }

    @ViewBuilder
    private var cornerView: some View {
        Image(systemName: "antenna.radiowaves.left.and.right")
            .foregroundStyle(statusColor)
            .widgetLabel {
                Text(statusLine)
            }
    }
}

struct MeshWatchComplication: Widget {
    let kind = "MeshWatchComplication"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MeshWatchStatusProvider()) { entry in
            MeshWatchComplicationEntryView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("SwiftMesh Status")
        .description("Connection state and unread message count.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

/// The radio's battery as a gauge (estimated from voltage, so "≈").
struct MeshWatchBatteryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MeshWatchStatusEntry

    private var percent: Int? {
        guard let status = entry.status, status.isConnected, !status.isStale(at: entry.date) else { return nil }
        return status.batteryPercent
    }

    var body: some View {
        switch family {
        case .accessoryCorner:
            Image(systemName: "battery.75percent")
                .widgetLabel {
                    Gauge(value: Double(percent ?? 0), in: 0...100) {
                        Text("Node")
                    }
                }
        default:
            Gauge(value: Double(percent ?? 0), in: 0...100) {
                Image(systemName: "antenna.radiowaves.left.and.right")
            } currentValueLabel: {
                Text(percent.map { "\($0)" } ?? "--")
            }
            .gaugeStyle(.accessoryCircular)
        }
    }
}

struct MeshWatchBatteryComplication: Widget {
    let kind = "MeshWatchBatteryComplication"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MeshWatchStatusProvider()) { entry in
            MeshWatchBatteryView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Node Battery")
        .description("Your MeshCore radio's estimated battery level.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner])
    }
}

@main
struct SwiftMeshWatchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        MeshWatchComplication()
        MeshWatchBatteryComplication()
    }
}
