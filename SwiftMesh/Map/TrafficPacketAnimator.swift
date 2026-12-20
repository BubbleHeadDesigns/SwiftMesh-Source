//
//  TrafficPacketAnimator.swift
//  SwiftMesh
//
//  Animates live traffic on the map: each packet heard is drawn as a
//  glowing dot that travels its path hop by hop, from where it started to
//  the connected node, revealing the path behind it. The packet's hops all
//  happened before the radio heard it, so this is a quick replay of its
//  journey. The trail never extends ahead of the dot.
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
    /// More than this many at once and the oldest are dropped.
    private static let maximumFlights = 40
    private struct Flight {
        let coordinates: [CLLocationCoordinate2D]
        let start: CFTimeInterval
        let dot: CALayer
        let trail: CAShapeLayer
        var duration: CFTimeInterval { CFTimeInterval(coordinates.count - 1) * LiveTraffic.hopDuration }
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

    /// Select the same survivors as trimming after launch, without building
    /// layers for packets that would be discarded before the first frame.
    static func launchable(_ input: [LiveTraffic.Flight], after cutoff: Date, now: Date) -> [LiveTraffic.Flight] {
        var selected: [LiveTraffic.Flight] = []
        for flight in input.reversed() where flight.replayStart > cutoff {
            guard now.timeIntervalSince(flight.replayStart) < flight.duration + LiveTraffic.arrivalFade else { continue }
            selected.append(flight)
            if selected.count == maximumFlights { break }
        }
        return selected.reversed()
    }

    /// Starts a dot for each flight newer than the last one launched.
    func launch(_ newFlights: [LiveTraffic.Flight]) {
        guard !newFlights.isEmpty, !Self.reduceMotion else { stop(); return }
        let cutoff = launchedThrough ?? .distantPast
        guard let newest = newFlights.lazy.map(\.replayStart).max(), newest > cutoff else { return }
        launchedThrough = newest
        // Nothing to animate for a map that isn't on screen (another tab
        // selected, the app in the background).
        guard mapView?.window != nil else { return }

        let now = CACurrentMediaTime()
        let renderTime = Date.now
        let fresh = Self.launchable(newFlights, after: cutoff, now: renderTime)
        guard !fresh.isEmpty else { return }
        while flights.count + fresh.count > Self.maximumFlights {
            remove(flights.removeFirst())
        }
        for flight in fresh {
            let age = max(0, renderTime.timeIntervalSince(flight.replayStart))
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
            flights.append(Flight(coordinates: coordinates, start: now - age, dot: dot, trail: trail))
        }
        startTimer()
        tick()
    }

    func stop() {
        launchedThrough = nil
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
            let fade = LiveTraffic.arrivalFade
            guard elapsed < flight.duration + fade else {
                remove(flight)
                return true
            }
            let points = flight.coordinates.map { mapView.convert($0, toPointTo: canvas) }
            let frame = Self.trace(points: points, elapsed: elapsed)
            flight.dot.position = frame.position
            flight.trail.path = frame.path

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

    /// The last point is shared by the dot and the visible path.
    static func trace(points: [CGPoint], elapsed: TimeInterval) -> (position: CGPoint, path: CGPath) {
        precondition(points.count >= 2)
        let progress = min(max(0, elapsed) / LiveTraffic.hopDuration, Double(points.count - 1))
        let hop = min(Int(progress), points.count - 2)
        let t = ease(progress - Double(hop))
        let from = points[hop], to = points[hop + 1]
        let position = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
        let path = CGMutablePath()
        path.move(to: points[0])
        for point in points.dropFirst().prefix(hop) { path.addLine(to: point) }
        path.addLine(to: position)
        return (position, path)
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
