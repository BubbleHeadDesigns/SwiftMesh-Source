//
//  MeshStatusWidget.swift
//  SwiftMeshWidgets
//
//  Home Screen widget (Nice: "Widgets", docs/PLAN.md phase 10). Reads the
//  snapshot the app writes to the shared App Group container on
//  backgrounding — a widget extension is a separate process with no access
//  to the app's live BLE connection or MeshCoreSession, so this can only
//  ever be "as of the last time the app ran," not a live status.
//

import WidgetKit
import SwiftUI
import AppIntents

struct MeshStatusEntry: TimelineEntry {
    let date: Date
    let snapshots: [DeviceWidgetSnapshot]
}

struct MeshStatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> MeshStatusEntry {
        MeshStatusEntry(date: .now, snapshots: [
            DeviceWidgetSnapshot(
                profileID: "placeholder",
                displayName: "My Node",
                isConnected: true,
                unreadCount: 2,
                lastMessagePreview: "Hey, testing the mesh!",
                updatedAt: .now
            )
        ])
    }

    func getSnapshot(in context: Context, completion: @escaping (MeshStatusEntry) -> Void) {
        completion(MeshStatusEntry(date: .now, snapshots: WidgetSnapshotStore.loadSurfacesEnabledSnapshots()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MeshStatusEntry>) -> Void) {
        let snapshots = WidgetSnapshotStore.loadSurfacesEnabledSnapshots()
        var entries = [MeshStatusEntry(date: .now, snapshots: snapshots)]
        // A second entry at the moment the newest snapshot goes stale, so
        // the widget stops claiming "Connected" for a killed or suspended
        // app without waiting for the hourly refresh.
        if let newest = snapshots.map(\.snapshotAt).max() {
            let staleAt = newest.addingTimeInterval(DeviceWidgetSnapshot.staleAfter + 1)
            if staleAt > .now {
                entries.append(MeshStatusEntry(date: staleAt, snapshots: snapshots))
            }
        }
        // The app pushes a fresh snapshot (and reloads timelines) on status
        // changes and when it backgrounds; this periodic re-check covers
        // the app not being opened in a while.
        let nextRefresh = Date().addingTimeInterval(60 * 60)
        completion(Timeline(entries: entries, policy: .after(nextRefresh)))
    }
}

struct MeshStatusWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MeshStatusEntry

    var body: some View {
        if entry.snapshots.isEmpty {
            emptyView
        } else if family == .systemSmall {
            smallView
        } else {
            mediumView
        }
    }

    @ViewBuilder
    private var emptyView: some View {
        if !WidgetSnapshotStore.isWidgetEnabled {
            VStack(spacing: 4) {
                Image(systemName: "rectangle.dashed")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("Widget disabled")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Enable Status Surfaces in SwiftMesh Settings")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 4) {
                Image(systemName: "antenna.radiowaves.left.and.right.slash")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("No devices").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var totalUnread: Int { entry.snapshots.reduce(0) { $0 + $1.unreadCount } }

    private func isConnected(_ snapshot: DeviceWidgetSnapshot?) -> Bool {
        snapshot?.isConnectedAndFresh(at: entry.date) == true
    }

    private var smallView: some View {
        let primary = entry.snapshots.first
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isConnected(primary) ? Color.green : Color.secondary)
                    .frame(width: 8, height: 8)
                Text(primary?.displayName ?? "SwiftMesh")
                    .font(.headline)
                    .lineLimit(1)
            }
            Spacer()
            if totalUnread > 0 {
                Text("\(totalUnread) unread")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                if isConnected(primary) {
                    Text("Connected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let primary, primary.isConnected {
                    // Was connected when last written, but the app hasn't
                    // updated since; say how old the information is.
                    Text("As of \(primary.snapshotAt, style: .relative) ago")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Disconnected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            // Raw millivolts, deliberately — matching the Live Activity and
            // the rest of the app (Diagnostics, Device tab): the vendored
            // package's own docs warn that a percentage needs a
            // hardware-specific battery curve it doesn't provide.
            if let battery = primary?.batteryMillivolts {
                Label("\(battery) mV", systemImage: "battery.100")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .labelStyle(.titleAndIcon)
            }
            Spacer(minLength: 0)
            // Interactive widget button (iOS 17+) — opens the app to
            // actually send, since a flood advertisement needs the app's
            // own live BLE session (see WidgetSendAdvertisementIntent).
            Button(intent: WidgetSendAdvertisementIntent()) {
                Label("Advertise", systemImage: "dot.radiowaves.left.and.right")
                    .font(.caption2.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .tint(.accentColor)
            .disabled(!isConnected(primary))
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(entry.snapshots.prefix(3)) { snapshot in
                HStack {
                    Circle()
                        .fill(isConnected(snapshot) ? Color.green : Color.secondary)
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading) {
                        Text(snapshot.displayName).font(.subheadline.bold()).lineLimit(1)
                        if let preview = snapshot.lastMessagePreview {
                            Text(preview).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                .privacySensitive()
                        }
                    }
                    Spacer()
                    if let battery = snapshot.batteryMillivolts {
                        Text("\(battery) mV")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if snapshot.unreadCount > 0 {
                        Text("\(snapshot.unreadCount)")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.accentColor, in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct MeshStatusWidget: Widget {
    let kind = "dev.swiftmesh.mesh.MeshStatusWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MeshStatusProvider()) { entry in
            MeshStatusWidgetEntryView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Mesh Status")
        .description("Connection status and unread messages for your MeshCore node.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
