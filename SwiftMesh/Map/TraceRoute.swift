//
//  TraceRoute.swift
//  SwiftMesh
//
//  Turns the last path trace into map segments. A trace names each repeater
//  only by a short public-key prefix and reports the SNR it was heard at, so
//  each hop is placed at the one known contact with a location whose key
//  starts with that prefix. A hop that matches no located contact, or more
//  than one, is skipped rather than guessed; the route then joins the
//  nearest placed hops on either side.
//

import Foundation
import MeshCore
import SwiftUI

enum TraceRoute {
    struct Point: Equatable {
        let latitude: Double
        let longitude: Double
    }

    struct Segment: Equatable {
        let start: Point
        let end: Point
        /// SNR (dB) at which the node at `end` heard this hop.
        let snr: Double
    }

    /// - Parameters:
    ///   - origin: The connected node's own position, where the trace starts.
    ///   - target: The traced contact's position; the trace's last entry
    ///     (which carries no key prefix) is placed here.
    ///   - locate: Position of the single located contact whose public key
    ///     starts with the given prefix bytes, or nil.
    static func segments(
        trace: TraceInfo,
        origin: Point?,
        target: Point?,
        locate: (Data) -> Point?
    ) -> [Segment] {
        var segments: [Segment] = []
        var previous = origin
        for node in trace.path {
            let point: Point?
            if let hash = node.hashBytes {
                point = locate(hash)
            } else {
                point = target
            }
            guard let point else { continue }
            if let previous, previous != point {
                segments.append(Segment(start: previous, end: point, snr: node.snr))
            }
            previous = point
        }
        return segments
    }

    /// Green for a strong link, yellow for workable, red for marginal. LoRa
    /// still decodes below 0 dB SNR, so the bands sit lower than they would
    /// for most radios.
    static func color(forSNR snr: Double) -> Color {
        switch snr {
        case 5...: .green
        case -5..<5: .yellow
        default: .red
        }
    }
}
