//
//  MeshStatusLiveActivity.swift
//  SwiftMeshWidgets
//
//  Lock Screen and Dynamic Island UI for status updates.
//

import SwiftUI
import WidgetKit
import ActivityKit
import Foundation

    struct MeshStatusLiveActivity: Widget {
    private let kind = "dev.swiftmesh.mesh.MeshStatusLiveActivity"

    private typealias State = MeshStatusActivityAttributes.ContentState

    private func statusBadge(connected: Bool) -> some View {
        Image(systemName: connected
            ? "antenna.radiowaves.left.and.right"
            : "antenna.radiowaves.left.and.right.slash")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background((connected ? Color.accentColor : Color.gray), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func unreadBadge(_ count: Int) -> some View {
        Text("\(count)")
            .font(.caption2.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.accentColor, in: Capsule())
            .accessibilityLabel("\(count) unread messages")
    }

    private func batterySymbol(percent: Int) -> String {
        switch percent {
        case 88...: "battery.100percent"
        case 63..<88: "battery.75percent"
        case 38..<63: "battery.50percent"
        case 13..<38: "battery.25percent"
        default: "battery.0percent"
        }
    }

    /// "≈NN%" with the voltage under it — the percentage is only an
    /// estimate from voltage (see `BatteryEstimate`).
    private func batteryColumn(_ millivolts: Int) -> some View {
        let percent = BatteryEstimate.percent(millivolts: millivolts)
        return VStack(alignment: .trailing, spacing: 1) {
            HStack(spacing: 5) {
                Image(systemName: batterySymbol(percent: percent))
                    .foregroundStyle(percent < 20 ? Color.red : Color.accentColor)
                Text("≈\(percent)%")
                    .font(.headline)
            }
            Text(String(format: "%.2f V", Double(millivolts) / 1000))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// "Live · ➤ 35.6904, -84.0003" under the node name.
    private func statusLine(_ state: State) -> some View {
        HStack(spacing: 4) {
            Text(state.isConnected ? "Live" : "Offline")
                .foregroundStyle(state.isConnected ? Color.accentColor : Color.secondary)
            if let latitude = state.latitude, let longitude = state.longitude {
                Image(systemName: "location.fill")
                    .foregroundStyle(Color.accentColor)
                Text(String(format: "%.4f, %.4f", latitude, longitude))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .lineLimit(1)
    }

    private func header(_ state: State) -> some View {
        HStack(alignment: .center, spacing: 10) {
            statusBadge(connected: state.isConnected)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.nodeName ?? state.summary)
                    .font(.headline)
                    .lineLimit(1)
                statusLine(state)
            }
            Spacer(minLength: 6)
            if let battery = state.batteryMillivolts {
                batteryColumn(battery)
            }
        }
    }

    private func conversationSymbol(_ kind: String?) -> String {
        switch kind {
        case "channel": "number"
        case "room": "person.3.fill"
        default: "person.fill"
        }
    }

    /// Sender · conversation · time, then the text — or the detail line
    /// when there's no message yet.
    private func messageRow(_ state: State) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: conversationSymbol(state.lastKind))
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Color.accentColor.opacity(0.85), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if let sender = state.lastSender {
                        Text(sender)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    if let conversation = state.lastConversation {
                        Text(state.lastSender == nil ? conversation : "· \(conversation)")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                    }
                    if let at = state.lastMessageAt {
                        Text(at, style: .relative)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                }
                Text(state.lastBody ?? state.latestPreview ?? state.detailLine)
                    .font(.subheadline)
                    .lineLimit(1)
                    // Hidden on a locked device unless the person allows it.
                    .privacySensitive(state.lastBody != nil || state.latestPreview != nil)
            }
            Spacer(minLength: 4)
            if state.unreadCount > 0 {
                unreadBadge(state.unreadCount)
            }
        }
    }

    private func stat(_ value: String, _ label: LocalizedStringKey, highlighted: Bool = false) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(highlighted ? Color.accentColor : Color.primary)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
    }

    /// RSSI / SNR / Noise / Unread / Nodes heard in the last hour.
    private func statsRow(_ state: State) -> some View {
        HStack(spacing: 0) {
            stat(state.rssi.map { "\($0)" } ?? "—", "RSSI")
            stat(state.snr.map { String(format: "%.1f", $0) } ?? "—", "SNR")
            stat(state.noiseFloor.map { "\($0)" } ?? "—", "Noise")
            stat("\(state.unreadCount)", "Unread", highlighted: state.unreadCount > 0)
            stat(state.nodesHeardLastHour.map { "\($0)" } ?? "\(state.contactCount)",
                 state.nodesHeardLastHour == nil ? "Nodes" : "Nodes 1h")
        }
    }

    /// Other saved devices with unread mail waiting — see
    /// `DeviceStatusLine`'s header note. One line so the Lock Screen
    /// layout keeps its height.
    private func alsoWaitingLine(_ lines: [MeshStatusActivityAttributes.DeviceStatusLine]) -> some View {
        let list = lines.map { "\($0.name) \($0.unreadCount)" }.joined(separator: " · ")
        return Text("Also waiting: \(list)")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MeshStatusActivityAttributes.self) { context in
            ActivityFamilySwitch {
                // Apple Watch Smart Stack (and CarPlay): a compact layout
                // sized for the small family instead of a crop of this one.
                MeshStatusSmallActivityView(state: context.state)
            } medium: {
                // Lock screen: node header, latest message, then radio stats.
                // Relative timestamps auto-update without any app involvement.
                VStack(alignment: .leading, spacing: 12) {
                    header(context.state)
                    messageRow(context.state)
                    statsRow(context.state)
                    if !context.state.deviceLines.isEmpty {
                        alsoWaitingLine(context.state.deviceLines)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .activityBackgroundTint(Color.black.opacity(0.85))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(context.state.nodeName ?? context.state.summary,
                              systemImage: context.state.isConnected
                                ? "antenna.radiowaves.left.and.right"
                                : "antenna.radiowaves.left.and.right.slash")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Text(context.state.isConnected ? "Live" : "Offline")
                            .font(.caption2)
                            .foregroundStyle(context.state.isConnected ? Color.accentColor : Color.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let battery = context.state.batteryMillivolts {
                        batteryColumn(battery)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        messageRow(context.state)
                        statsRow(context.state)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isConnected
                    ? "antenna.radiowaves.left.and.right"
                    : "antenna.radiowaves.left.and.right.slash")
            } compactTrailing: {
                if context.state.unreadCount > 0 {
                    Text("\(min(context.state.unreadCount, 99))")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.accentColor, in: Capsule())
                }
            } minimal: {
                Image(systemName: "antenna.radiowaves.left.and.right")
            }
            // `meshcore` is the only URL scheme the app registers
            // (project.yml CFBundleURLTypes); the previous `swiftmesh://`
            // value matched nothing, so tapping the Live Activity did not
            // open the app. RootView ignores the `status` host explicitly.
            .widgetURL(URL(string: "meshcore://status"))
            .keylineTint(.accentColor)
        }
        .supplementalActivityFamilies([.small, .medium])
    }
}

/// Picks the layout for the family the system is rendering.
private struct ActivityFamilySwitch<Small: View, Medium: View>: View {
    @Environment(\.activityFamily) private var family
    @ViewBuilder let small: () -> Small
    @ViewBuilder let medium: () -> Medium

    var body: some View {
        switch family {
        case .small: small()
        default: medium()
        }
    }
}

/// The Live Activity on Apple Watch: node, unread count, the latest sender
/// and battery, in the space a Smart Stack card has.
private struct MeshStatusSmallActivityView: View {
    let state: MeshStatusActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: state.isConnected ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                    .foregroundStyle(state.isConnected ? Color.accentColor : Color.secondary)
                Text(state.nodeName ?? state.summary)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if state.unreadCount > 0 {
                    Text("\(min(state.unreadCount, 99))")
                        .font(.caption2.bold())
                        .padding(.horizontal, 5)
                        .background(Color.accentColor, in: Capsule())
                }
            }
            if let sender = state.lastSender {
                Text(sender).font(.caption.bold()).lineLimit(1)
                if let body = state.lastBody {
                    Text(body).font(.caption2).foregroundStyle(.secondary).lineLimit(2).privacySensitive()
                }
            } else {
                Text(state.isConnected ? "Connected" : "Offline").font(.caption).foregroundStyle(.secondary)
            }
            if let battery = state.batteryMillivolts {
                Text("≈\(BatteryEstimate.percent(millivolts: battery))%")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
