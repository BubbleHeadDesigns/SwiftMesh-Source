//
//  TrafficPacketAnimator.swift
//  SwiftMesh
//
//  Animates live traffic on the map: each packet heard is drawn as a
//  glowing dot that travels its path hop by hop, from where it started to
//  the connected node, leaving a short bright trail. The packet's hops all
//  happened before the radio heard it, so this is a quick replay of its
//  journey, not real time. The static traffic lines (LiveTraffic.segments)
//  stay underneath.
//
//  The dots live in a transparent, non-interactive view laid over the map
//  and are repositioned every frame from their map coordinates, so they
//  follow the map while it's panned or zoomed.
//

import Foundation
import MapKit
import QuartzCore
import SwiftUI
#if os(iOS)
import UIKit
private typealias PlatformView = UIView
private typealias PlatformColor = UIColor
#elseif os(macOS)
import AppKit
private typealias PlatformView = NSView
private typealias PlatformColor = NSColor
#endif

@MainActor
final class TrafficPacketAnimator {
    /// How long a packet takes to cross one hop.
    nonisolated static let hopDuration: CFTimeInterval = 0.8
    /// More than this many at once and the oldest are dropped.
    private static let maximumFlights = 40
    /// Packets older than this when first seen (opening the map, turning
    /// the overlay on) aren't replayed.
    private static let launchWindow: TimeInterval = 3

    private struct Flight {
        let coordinates: [CLLocationCoordinate2D]
        let start: CFTimeInterval
        let dot: CALayer
        let trail: CAShapeLayer
        var duration: CFTimeInterval { CFTimeInterval(coordinates.count - 1) * TrafficPacketAnimator.hopDuration }
    }

    private weak var mapView: MKMapView?
    private let canvas = PassthroughView()
    private var flights: [Flight] = []
    private var timer: Timer?
    /// The newest packet already launched; only later ones are animated.
    private var launchedThrough: Date?

    init(mapView: MKMapView) {
        self.mapView = mapView
        canvas.frame = mapView.bounds
        #if os(iOS)
        canvas.isUserInteractionEnabled = false
        canvas.backgroundColor = .clear
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        #elseif os(macOS)
        canvas.wantsLayer = true
        canvas.autoresizingMask = [.width, .height]
        #endif
        mapView.addSubview(canvas)
    }

    /// Starts a dot for each flight newer than the last one launched.
    func launch(_ newFlights: [LiveTraffic.Flight]) {
        let cutoff = launchedThrough ?? Date.now.addingTimeInterval(-Self.launchWindow)
        let fresh = newFlights.filter { $0.receivedAt > cutoff }
        if let newest = newFlights.map(\.receivedAt).max() {
            launchedThrough = max(launchedThrough ?? newest, newest)
        } else if launchedThrough == nil {
            launchedThrough = cutoff
        }
        // Nothing to animate for a map that isn't on screen (another tab
        // selected, the app in the background).
        guard !fresh.isEmpty, !Self.reduceMotion, mapView?.window != nil else { return }

        let now = CACurrentMediaTime()
        for flight in fresh {
            let color = PlatformColor(flight.kind.color)
            let trail = CAShapeLayer()
            trail.fillColor = nil
            trail.strokeColor = color.withAlphaComponent(0.9).cgColor
            trail.lineWidth = 4
            trail.lineCap = .round
            trail.lineJoin = .round

            let dot = CALayer()
            dot.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
            dot.cornerRadius = 6
            dot.backgroundColor = color.cgColor
            dot.borderColor = PlatformColor.white.cgColor
            dot.borderWidth = 2
            dot.shadowColor = color.cgColor
            dot.shadowOpacity = 1
            dot.shadowRadius = 6
            dot.shadowOffset = .zero

            canvasLayer?.addSublayer(trail)
            canvasLayer?.addSublayer(dot)
            let coordinates = flight.points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            flights.append(Flight(coordinates: coordinates, start: now, dot: dot, trail: trail))
        }
        while flights.count > Self.maximumFlights {
            remove(flights.removeFirst())
        }
        startTimer()
        tick()
    }

    func stop() {
        flights.forEach(remove)
        flights.removeAll()
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Frames

    private var canvasLayer: CALayer? { canvas.layer }

    private static var reduceMotion: Bool {
        #if os(iOS)
        UIAccessibility.isReduceMotionEnabled
        #elseif os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #endif
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            // The run loop keeps a repeating timer alive on its own. If the
            // map (and so this animator) goes away mid-flight, stop it here;
            // it used to fire 60 times a second, doing nothing, until the
            // app quit.
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated { self.tick() }
        }
        // .common so dots keep moving while the map is being dragged.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard let mapView else { stop(); return }
        let now = CACurrentMediaTime()
        // Moving layers by hand; don't let Core Animation ease each move.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        flights.removeAll { flight in
            let elapsed = now - flight.start
            // A short fade at the end, once the dot has reached the node.
            let fade: CFTimeInterval = 0.4
            guard elapsed < flight.duration + fade else {
                remove(flight)
                return true
            }
            let points = flight.coordinates.map { mapView.convert($0, toPointTo: canvas) }
            let progress = min(elapsed / Self.hopDuration, Double(points.count - 1))
            let hop = min(Int(progress), points.count - 2)
            let t = Self.ease(progress - Double(hop))
            let from = points[hop], to = points[hop + 1]
            let position = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
            flight.dot.position = position

            // The trail runs from the start of the current hop to the dot.
            let path = CGMutablePath()
            path.move(to: from)
            path.addLine(to: position)
            flight.trail.path = path

            let opacity = Float(elapsed > flight.duration ? max(0, 1 - (elapsed - flight.duration) / fade) : 1)
            flight.dot.opacity = opacity
            flight.trail.opacity = opacity
            return false
        }
        CATransaction.commit()
        if flights.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    private func remove(_ flight: Flight) {
        flight.dot.removeFromSuperlayer()
        flight.trail.removeFromSuperlayer()
    }

    /// Ease in and out within each hop, so the dot visibly pauses at each
    /// repeater.
    private static func ease(_ t: Double) -> Double {
        t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
    }
}

/// Lets every touch and click through to the map underneath.
private final class PassthroughView: PlatformView {
    #if os(iOS)
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
    #elseif os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #endif
}
