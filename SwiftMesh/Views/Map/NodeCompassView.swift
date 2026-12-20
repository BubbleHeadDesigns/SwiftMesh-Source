//
//  NodeCompassView.swift
//  SwiftMesh
//
//  Points an arrow at a node from wherever the phone is, with distance and
//  bearing — for walking or driving to a repeater. Uses the phone's own
//  location and compass heading (LocationManager) and the node's advertised
//  position; without a compass (Mac, some iPads) the arrow is drawn relative
//  to north instead.
//

import SwiftUI
import CoreLocation

/// Direction math, separate from the view so it can be tested.
enum NodeCompass {
    /// Degrees to rotate an up-pointing arrow so it points at the target:
    /// the target's bearing relative to where the phone is facing, in 0..<360.
    static func arrowRotation(bearingToTarget: Double, heading: Double?) -> Double {
        let relative = bearingToTarget - (heading ?? 0)
        let normalized = relative.truncatingRemainder(dividingBy: 360)
        return normalized < 0 ? normalized + 360 : normalized
    }
}

struct NodeCompassView: View {
    let nodeName: String
    let nodeCoordinate: CLLocationCoordinate2D

    private var location: LocationManager { LocationManager.shared }
    private static let updateReason = "nodeCompass"

    var body: some View {
        VStack(spacing: 24) {
            if let here = location.currentLocation {
                let bearing = GeoMath.bearingDegrees(here, nodeCoordinate)
                let distance = GeoMath.distanceMeters(here, nodeCoordinate)
                let rotation = NodeCompass.arrowRotation(bearingToTarget: bearing, heading: location.headingDegrees)

                Image(systemName: "location.north.fill")
                    .font(.system(size: 120, weight: .regular))
                    .foregroundStyle(Color.accentColor)
                    // Not animated: crossing 359° → 0° would swing the
                    // arrow the long way round.
                    .rotationEffect(.degrees(rotation))
                    .accessibilityLabel("Direction to \(nodeName)")
                    .accessibilityValue(GeoMath.formattedBearing(bearing))

                VStack(spacing: 6) {
                    Text(GeoMath.formattedDistance(distance))
                        .font(.largeTitle.monospacedDigit().bold())
                    Text("Bearing \(GeoMath.formattedBearing(bearing))")
                        .font(.title3.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if location.headingDegrees == nil {
                    Text("No compass on this device — the arrow points relative to north, so hold the top of the screen north.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            } else {
                ContentUnavailableView(
                    "Waiting for Your Location",
                    systemImage: "location.slash",
                    description: Text("Allow location access for SwiftMesh to point the way to \(nodeName).")
                )
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(nodeName)
        .onAppear {
            location.requestAuthorization()
            location.startUpdating(reason: Self.updateReason, needsHeading: true)
        }
        .onDisappear {
            location.stopUpdating(reason: Self.updateReason)
        }
    }
}
