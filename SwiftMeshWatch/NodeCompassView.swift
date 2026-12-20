//
//  NodeCompassView.swift
//  SwiftMeshWatch
//
//  Points at a node using the watch's heading, with the distance and how
//  long ago it was heard. The watch taps your wrist when you turn to face
//  it (within WatchCompass.onTargetTolerance), so you can walk toward a
//  node without staring at the screen.
//

import SwiftUI
import CoreLocation
import WatchKit

struct NodeCompassView: View {
    let node: WatchNode
    /// Used for the distance when the watch has no GPS fix (the radio's own
    /// advertised position).
    let fallbackOrigin: CLLocationCoordinate2D?
    @Environment(WatchLocation.self) private var location
    @State private var wasOnTarget = false

    private var target: CLLocationCoordinate2D? {
        guard let lat = node.latitude, let lon = node.longitude else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    private var origin: CLLocationCoordinate2D? { location.coordinate ?? fallbackOrigin }

    private var bearing: Double? {
        guard let origin, let target else { return nil }
        return GeoMath.bearingDegrees(origin, target)
    }

    private var relative: Double? {
        guard let bearing, let heading = location.heading else { return nil }
        return WatchCompass.relativeBearing(target: bearing, heading: heading)
    }

    private var isOnTarget: Bool {
        guard let relative else { return false }
        return abs(relative) <= WatchCompass.onTargetTolerance
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if target == nil {
                    ContentUnavailableView(
                        "No Position",
                        systemImage: "location.slash",
                        description: Text("\(node.name) hasn't advertised where it is.")
                    )
                } else {
                    compass
                    details
                }
                if let threadKey = node.threadKey {
                    NavigationLink(value: WatchChatSummary(
                        threadKey: threadKey, title: node.name, lastMessagePreview: nil,
                        unreadCount: 0, updatedAt: .now, isChannel: false
                    )) {
                        Label("Message", systemImage: "bubble.left.fill")
                    }
                }
            }
        }
        .navigationTitle(node.name)
        .onAppear { location.start(heading: true) }
        .onDisappear { location.stop() }
        .onChange(of: isOnTarget) { _, onTarget in
            // One tap on turning to face it, not a buzz on every update.
            if onTarget, !wasOnTarget { WKInterfaceDevice.current().play(.directionUp) }
            wasOnTarget = onTarget
        }
    }

    @ViewBuilder
    private var compass: some View {
        ZStack {
            Circle()
                .stroke(isOnTarget ? Color.green : Color.secondary.opacity(0.5), lineWidth: 3)
            if let relative {
                Image(systemName: "location.north.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(isOnTarget ? Color.green : Color.accentColor)
                    .rotationEffect(.degrees(relative))
                    .animation(.easeOut(duration: 0.2), value: relative)
                    .accessibilityLabel(directionDescription(relative))
            } else {
                VStack(spacing: 2) {
                    Image(systemName: "location.north.line").font(.title2).foregroundStyle(.secondary)
                    Text(location.headingAvailable ? "Finding heading…" : "No compass")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 110, height: 110)
    }

    @ViewBuilder
    private var details: some View {
        VStack(spacing: 2) {
            if let origin, let target {
                Text(GeoMath.formattedDistance(GeoMath.distanceMeters(origin, target))).font(.headline)
            }
            if let bearing {
                Text(GeoMath.formattedBearing(bearing)).font(.caption).foregroundStyle(.secondary)
            }
            Text("Heard \(node.lastHeard, style: .relative) ago").font(.caption2).foregroundStyle(.secondary)
            if location.coordinate == nil {
                Text(location.isDenied ? "Location is off for SwiftMesh. Distance is from your radio's position." : "Distance is from your radio's position until the watch gets a fix.")
                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
    }

    private func directionDescription(_ relative: Double) -> String {
        if abs(relative) <= WatchCompass.onTargetTolerance { return String(localized: "Straight ahead") }
        let degrees = Int(abs(relative).rounded())
        return relative > 0 ? String(localized: "\(degrees) degrees to the right") : String(localized: "\(degrees) degrees to the left")
    }
}
