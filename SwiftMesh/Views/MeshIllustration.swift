//
//  MeshIllustration.swift
//  SwiftMesh
//
//  A small animated picture of the app icon's mesh: radios linked up, with
//  a packet hopping from link to link and the nodes gently glowing. Used
//  for empty states and onboarding. Still (no motion) with Reduce Motion.
//

import SwiftUI

struct MeshIllustration: View {
    var size: CGFloat = 120
    var tint: Color = .accentColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Node positions in unit space, matching the app icon's layout.
    private static let nodes: [CGPoint] = [
        CGPoint(x: 0.50, y: 0.52), // hub
        CGPoint(x: 0.31, y: 0.28), CGPoint(x: 0.51, y: 0.21), CGPoint(x: 0.76, y: 0.47),
        CGPoint(x: 0.25, y: 0.67), CGPoint(x: 0.67, y: 0.76),
    ]
    private static let links: [(Int, Int)] = [(0, 1), (0, 2), (0, 3), (0, 4), (0, 5), (1, 4), (2, 3)]
    /// The packet's route: out to a node, back through the hub, onward.
    private static let route: [Int] = [4, 0, 2, 3, 0, 5, 0, 1, 4]

    var body: some View {
        // 20 frames a second is plenty for a slowly drifting packet; the
        // default redrew at the display's full rate (up to 120 Hz) for as
        // long as an empty screen was showing.
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { timeline in
            Canvas { context, canvasSize in
                let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                draw(in: &context, size: canvasSize, time: t)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        func point(_ index: Int) -> CGPoint {
            CGPoint(x: Self.nodes[index].x * size.width, y: Self.nodes[index].y * size.height)
        }
        let unit = min(size.width, size.height)

        for (a, b) in Self.links {
            var path = Path()
            path.move(to: point(a)); path.addLine(to: point(b))
            context.stroke(path, with: .color(tint.opacity(0.45)), style: StrokeStyle(lineWidth: unit * 0.025, lineCap: .round))
        }

        // The packet: 0.7 s per hop along the route.
        let hop = 0.7
        let step = Int(time / hop) % (Self.route.count - 1)
        let progress = (time / hop).truncatingRemainder(dividingBy: 1)
        let from = point(Self.route[step]), to = point(Self.route[step + 1])
        let eased = progress * progress * (3 - 2 * progress)
        let packet = CGPoint(x: from.x + (to.x - from.x) * eased, y: from.y + (to.y - from.y) * eased)

        for index in Self.nodes.indices {
            let center = point(index)
            let isHub = index == 0
            let radius = unit * (isHub ? 0.1 : 0.06)
            // A soft glow that swells as the packet arrives.
            let arrival = index == Self.route[step + 1] ? eased : 0
            let glow = radius * (1.8 + 0.6 * arrival)
            context.fill(Path(ellipseIn: CGRect(x: center.x - glow, y: center.y - glow, width: glow * 2, height: glow * 2)),
                         with: .color(tint.opacity(0.12 + 0.18 * arrival)))
            context.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                         with: .color(isHub ? tint : tint.opacity(0.85)))
            let inner = radius * 0.55
            context.fill(Path(ellipseIn: CGRect(x: center.x - inner, y: center.y - inner, width: inner * 2, height: inner * 2)),
                         with: .color(.white.opacity(isHub ? 0.95 : 0.8)))
        }

        let dot = unit * 0.035
        context.fill(Path(ellipseIn: CGRect(x: packet.x - dot * 2, y: packet.y - dot * 2, width: dot * 4, height: dot * 4)),
                     with: .color(tint.opacity(0.25)))
        context.fill(Path(ellipseIn: CGRect(x: packet.x - dot, y: packet.y - dot, width: dot * 2, height: dot * 2)),
                     with: .color(.white))
    }
}
