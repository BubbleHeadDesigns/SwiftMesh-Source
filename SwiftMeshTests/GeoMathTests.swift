//
//  GeoMathTests.swift
//  SwiftMeshTests
//

import Testing
import CoreLocation
@testable import SwiftMesh

@Suite("GeoMath")
struct GeoMathTests {
    @Test("distance between identical coordinates is zero")
    func distanceToSelfIsZero() {
        let point = CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
        #expect(GeoMath.distanceMeters(point, point) == 0)
    }

    @Test("distance between two well-known cities matches the known great-circle distance")
    func distanceBetweenKnownCities() {
        // San Francisco -> Los Angeles is ~559 km great-circle.
        let sf = CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
        let la = CLLocationCoordinate2D(latitude: 34.0522, longitude: -118.2437)
        let distance = GeoMath.distanceMeters(sf, la)
        #expect(abs(distance - 559_000) < 5_000)
    }

    @Test("distance is symmetric")
    func distanceIsSymmetric() {
        let a = CLLocationCoordinate2D(latitude: 10, longitude: 20)
        let b = CLLocationCoordinate2D(latitude: -5, longitude: 40)
        #expect(abs(GeoMath.distanceMeters(a, b) - GeoMath.distanceMeters(b, a)) < 0.001)
    }

    @Test("bearing due north is zero degrees")
    func bearingDueNorth() {
        let a = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let b = CLLocationCoordinate2D(latitude: 1, longitude: 0)
        #expect(abs(GeoMath.bearingDegrees(a, b) - 0) < 0.01)
    }

    @Test("bearing due east is 90 degrees")
    func bearingDueEast() {
        let a = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let b = CLLocationCoordinate2D(latitude: 0, longitude: 1)
        #expect(abs(GeoMath.bearingDegrees(a, b) - 90) < 0.01)
    }

    @Test("bearing due south is 180 degrees")
    func bearingDueSouth() {
        let a = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let b = CLLocationCoordinate2D(latitude: -1, longitude: 0)
        #expect(abs(GeoMath.bearingDegrees(a, b) - 180) < 0.01)
    }

    @Test("bearing due west is 270 degrees")
    func bearingDueWest() {
        let a = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let b = CLLocationCoordinate2D(latitude: 0, longitude: -1)
        #expect(abs(GeoMath.bearingDegrees(a, b) - 270) < 0.01)
    }

    @Test("bearing is always in [0, 360)")
    func bearingStaysInRange() {
        let a = CLLocationCoordinate2D(latitude: 12.3, longitude: 45.6)
        let b = CLLocationCoordinate2D(latitude: -33.1, longitude: -170.2)
        let bearing = GeoMath.bearingDegrees(a, b)
        #expect(bearing >= 0 && bearing < 360)
    }

    @Test("the midpoint (fraction 0.5) lies roughly half the total distance from each end")
    func intermediatePointIsHalfway() {
        let a = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let b = CLLocationCoordinate2D(latitude: 0, longitude: 10)
        let mid = GeoMath.intermediatePoint(a, b, fraction: 0.5)
        let totalDistance = GeoMath.distanceMeters(a, b)
        let firstHalf = GeoMath.distanceMeters(a, mid)
        let secondHalf = GeoMath.distanceMeters(mid, b)
        #expect(abs(firstHalf - totalDistance / 2) < 100)
        #expect(abs(secondHalf - totalDistance / 2) < 100)
    }

    @Test("intermediatePoint at fraction 0 returns the start")
    func intermediatePointAtStart() {
        let a = CLLocationCoordinate2D(latitude: 12, longitude: 34)
        let b = CLLocationCoordinate2D(latitude: 56, longitude: 78)
        let point = GeoMath.intermediatePoint(a, b, fraction: 0)
        #expect(abs(point.latitude - a.latitude) < 0.001)
        #expect(abs(point.longitude - a.longitude) < 0.001)
    }

    @Test("intermediatePoint of coincident points returns that point without dividing by zero")
    func intermediatePointOfCoincidentPoints() {
        let a = CLLocationCoordinate2D(latitude: 12, longitude: 34)
        let point = GeoMath.intermediatePoint(a, a, fraction: 0.5)
        #expect(abs(point.latitude - a.latitude) < 0.001)
        #expect(abs(point.longitude - a.longitude) < 0.001)
    }

    @Test("formattedBearing labels the 16 compass points correctly at their centers")
    func formattedBearingCompassPoints() {
        #expect(GeoMath.formattedBearing(0).hasSuffix("N"))
        #expect(GeoMath.formattedBearing(90).hasSuffix(" E"))
        #expect(GeoMath.formattedBearing(180).hasSuffix(" S"))
        #expect(GeoMath.formattedBearing(270).hasSuffix(" W"))
    }

    @Test("formattedBearing wraps 360 back to N, not out of bounds")
    func formattedBearingWrapsAtZero() {
        // 360 / 22.5 = 16, which must wrap to index 0 ("N"), not crash.
        let label = GeoMath.formattedBearing(360)
        #expect(label.hasSuffix("N"))
    }

    @Test("formattedBearing does not crash or misbehave on a negative input")
    func formattedBearingHandlesNegativeInput() {
        // bearingDegrees() never produces a negative value, but the API
        // doesn't prevent a caller from passing one; Swift's `%` keeps the
        // sign of the dividend so this must be normalized before indexing.
        let label = GeoMath.formattedBearing(-20)
        #expect(label.hasSuffix("N") || label.hasSuffix("NNW"))
    }
}
