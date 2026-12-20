//
//  MeshRadar.swift
//  SwiftMesh
//
//  The Dashboard's Mesh Radar: a north-up plot centred on you, with each
//  located node heard in the last day placed by bearing and distance, and a
//  ring that pulses out from the centre whenever the radio hears a packet.
//

import SwiftUI
import CoreLocation
import MeshCore

enum MeshRadar {
    /// How far back a node counts as "around".
    static let window: TimeInterval = 24 * 3600

    enum Kind {
        case repeater, room, companion

        init(typeRawValue: UInt8) {
            switch typeRawValue {
            case ContactType.repeater.rawValue: self = .repeater
            case ContactType.room.rawValue: self = .room
            default: self = .companion
            }
        }

        var color: Color {
            switch self {
            case .repeater: .blue
            case .room: .teal
            case .companion: .green
            }
        }
    }

    struct Blip: Identifiable, Equatable {
        let id: String
        /// Position in the unit circle: x east, y north, distance 0…1 from
        /// the centre (clamped to the edge beyond `rangeMeters`).
        let x: Double
        let y: Double
        let kind: Kind
        /// 0 for heard just now, 1 for heard `window` ago.
        let age: Double
    }

    struct Plot: Equatable {
        /// Distance the outer ring stands for.
        let rangeMeters: Double
        let blips: [Blip]
    }

    struct Node {
        let id: String
        let latitude: Double
        let longitude: Double
        let typeRawValue: UInt8
        let lastHeard: Date
    }

    /// The outer ring is a round 1/2/5 × 10ⁿ distance that takes in 90% of
    /// the nodes, so one far-off outlier doesn't squash everyone else into
    /// the centre; anything beyond it sits on the edge.
    static func plot(here: CLLocationCoordinate2D, nodes: [Node], now: Date, maxBlips: Int = 150) -> Plot {
        let recent = nodes
            .filter { ($0.latitude != 0 || $0.longitude != 0) && now.timeIntervalSince($0.lastHeard) <= window }
            .sorted { $0.lastHeard > $1.lastHeard }
            .prefix(maxBlips)
        let placed = recent.map { node -> (Node, Double, Double) in
            let there = CLLocationCoordinate2D(latitude: node.latitude, longitude: node.longitude)
            return (node, GeoMath.distanceMeters(here, there), GeoMath.bearingDegrees(here, there))
        }
        let distances = placed.map(\.1).sorted()
        let reference = distances.isEmpty ? 1000 : distances[min(distances.count - 1, Int(Double(distances.count) * 0.9))]
        let range = niceRange(above: max(reference, 500))
        let blips = placed.map { node, distance, bearing in
            let r = min(distance / range, 1)
            let angle = bearing * .pi / 180
            return Blip(
                id: node.id,
                x: r * sin(angle),
                y: r * cos(angle),
                kind: Kind(typeRawValue: node.typeRawValue),
                age: min(max(now.timeIntervalSince(node.lastHeard) / window, 0), 1)
            )
        }
        return Plot(rangeMeters: range, blips: blips)
    }

    /// Smallest 1, 2 or 5 × 10ⁿ metres at or above `meters`.
    static func niceRange(above meters: Double) -> Double {
        let exponent = floor(log10(meters))
        let base = pow(10, exponent)
        for step in [1.0, 2.0, 5.0, 10.0] where step * base >= meters {
            return step * base
        }
        return 10 * base
    }
}

/// The radar drawing itself: range rings, a north marker, node blips and the
/// packet pulse. `pulseCount` changing (one per packet heard) sends a ring
/// out from the centre.
struct MeshRadarView: View {
    let plot: MeshRadar.Plot?
    let pulseCount: Int
    var accent: Color = .accentColor

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            ZStack {
                Canvas { context, canvasSize in
                    let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                    let radius = size / 2 - 6
                    for fraction in [1.0 / 3, 2.0 / 3, 1.0] {
                        let r = radius * fraction
                        let ring = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                        context.stroke(ring, with: .color(accent.opacity(fraction == 1 ? 0.45 : 0.22)), lineWidth: 1)
                    }
                    var cross = Path()
                    cross.move(to: CGPoint(x: center.x, y: center.y - radius))
                    cross.addLine(to: CGPoint(x: center.x, y: center.y + radius))
                    cross.move(to: CGPoint(x: center.x - radius, y: center.y))
                    cross.addLine(to: CGPoint(x: center.x + radius, y: center.y))
                    context.stroke(cross, with: .color(accent.opacity(0.12)), lineWidth: 1)

                    for blip in plot?.blips ?? [] {
                        let point = CGPoint(x: center.x + blip.x * radius, y: center.y - blip.y * radius)
                        let dot = 3.5 + (1 - blip.age) * 2.5
                        let rect = CGRect(x: point.x - dot, y: point.y - dot, width: dot * 2, height: dot * 2)
                        context.fill(Path(ellipseIn: rect), with: .color(blip.kind.color.opacity(1 - blip.age * 0.75)))
                    }

                    // You, at the centre.
                    let me = CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)
                    context.fill(Path(ellipseIn: me), with: .color(accent))
                    context.stroke(Path(ellipseIn: me.insetBy(dx: -3, dy: -3)), with: .color(accent.opacity(0.4)), lineWidth: 1.5)
                }
                PulseRing(color: accent)
                    .frame(width: size - 12, height: size - 12)
                    .id(pulseCount)
                Text("N")
                    .font(.caption2.bold())
                    .foregroundStyle(accent.opacity(0.8))
                    .offset(y: -(size / 2) + 2)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .accessibilityHidden(true)
    }
}

/// One ring expanding from the centre and fading out. Re-created (via
/// `.id`) for each packet so each one animates afresh.
private struct PulseRing: View {
    let color: Color
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .stroke(color, lineWidth: 2)
            .scaleEffect(expanded ? 1 : 0.05)
            .opacity(expanded ? 0 : (reduceMotion ? 0 : 0.8))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.4)) { expanded = true }
            }
    }
}
