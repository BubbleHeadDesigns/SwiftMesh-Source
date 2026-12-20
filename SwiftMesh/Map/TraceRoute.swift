//
//  TraceRoute.swift
//  SwiftMesh
//
//  Turns the last path trace into map segments. A trace names each repeater
//  only by a short public-key prefix and reports the SNR it was heard at, so
//  each hop is placed at the one known contact with a location whose key
//  starts with that prefix. A hop that matches no located contact, or more
//  than one, is skipped rather than guessed; the route then joins the
//  nearest placed hops on either side. With the MeshCore map on, such a hop
//  is placed at the nearest candidate instead and drawn dashed.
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
        /// `end` is a best guess (MeshCoreMapDirectory on): drawn dashed.
        var isEstimated = false
    }

    /// Where a hop was placed, and whether that's a guess.
    struct Located: Equatable {
        let point: Point
        let isEstimated: Bool
    }

    /// - Parameters:
    ///   - origin: The connected node's own position, where the trace starts.
    ///   - target: The traced contact's position; the trace's last entry
    ///     (which carries no key prefix) is placed here.
    ///   - locate: Where the repeater with the given key prefix is, given
    ///     the last placed point (to pick the nearer of several), or nil.
    static func segments(
        trace: TraceInfo,
        origin: Point?,
        target: Point?,
        locate: (Data, Point?) -> Located?
    ) -> [Segment] {
        var segments: [Segment] = []
        var previous = origin
        for node in trace.path {
            let located: Located?
            if let hash = node.hashBytes {
                located = locate(hash, previous)
            } else {
                located = target.map { Located(point: $0, isEstimated: false) }
            }
            guard let located else { continue }
            if let previous, previous != located.point {
                segments.append(Segment(start: previous, end: located.point, snr: node.snr, isEstimated: located.isEstimated))
            }
            previous = located.point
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
