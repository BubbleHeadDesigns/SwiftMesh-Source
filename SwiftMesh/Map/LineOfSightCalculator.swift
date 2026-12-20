//
//  LineOfSightCalculator.swift
//  SwiftMesh
//
//  Fresnel-zone / line-of-sight analysis (Must), the same general approach
//  documented for MeshCore Open and MeshCore One: sample ground elevation
//  along the great-circle path from the Open-Meteo public elevation API
//  (no key required), then check first-Fresnel-zone clearance against a
//  4/3-effective-Earth-radius curvature model. This is standard RF
//  path-planning math, not MeshCore-specific.
//

import Foundation
import CoreLocation

struct LineOfSightSample: Identifiable {
    let id = UUID()
    let fraction: Double        // 0...1 along the path
    let distanceMeters: Double  // from the transmitter
    let groundElevationMeters: Double
    let lineOfSightHeightMeters: Double   // straight line tx->rx, curvature-corrected
    let fresnelRadiusMeters: Double
    /// lineOfSightHeight - 0.6 * fresnelRadius - groundElevation. Positive = clear.
    var clearanceMeters: Double { (lineOfSightHeightMeters - 0.6 * fresnelRadiusMeters) - groundElevationMeters }
    var isObstructed: Bool { clearanceMeters < 0 }
}

/// Retained only by the analysis sheet. An offline recalculation has no fetch path.
struct TerrainProfile {
    let from: CLLocationCoordinate2D
    let to: CLLocationCoordinate2D
    let elevations: [Double]
    let fetchedAt: Date

    func matches(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
        from.latitude == a.latitude && from.longitude == a.longitude &&
            to.latitude == b.latitude && to.longitude == b.longitude
    }
}

struct LineOfSightResult {
    let terrain: TerrainProfile
    let samples: [LineOfSightSample]
    var isClear: Bool { !samples.contains { $0.isObstructed } }
    var worstClearanceMeters: Double { samples.map(\.clearanceMeters).min() ?? 0 }
}

enum LineOfSightError: Error {
    case elevationFetchFailed
    case insufficientSamples
    case invalidParameters
}

enum LineOfSightCalculator {
    /// - Parameters:
    ///   - frequencyMHz: Radio frequency, e.g. 915 for US MeshCore.
    ///   - txHeightM/rxHeightM: Antenna height above ground at each end, in meters.
    ///   - sampleCount: Points along the path to check (more = smoother chart, more API load).
    static func analyze(
        from tx: CLLocationCoordinate2D,
        to rx: CLLocationCoordinate2D,
        frequencyMHz: Double,
        txHeightM: Double,
        rxHeightM: Double,
        sampleCount: Int = 32, session: URLSession = .shared
    ) async throws -> LineOfSightResult {
        // Below this, `fraction = i / (sampleCount - 1)` divides by zero.
        guard sampleCount >= 2 else { throw LineOfSightError.insufficientSamples }
        guard sampleCount <= 100, CLLocationCoordinate2DIsValid(tx), CLLocationCoordinate2DIsValid(rx),
              valid(frequencyMHz, txHeightM, rxHeightM) else { throw LineOfSightError.invalidParameters }
        let points = (0..<sampleCount).map { i -> CLLocationCoordinate2D in
            GeoMath.intermediatePoint(tx, rx, fraction: Double(i) / Double(sampleCount - 1))
        }
        let elevations = try await fetchElevations(points, session: session)
        guard elevations.count == points.count else { throw LineOfSightError.elevationFetchFailed }
        let terrain = TerrainProfile(from: tx, to: rx, elevations: elevations, fetchedAt: .now)
        return try recalculate(terrain, frequencyMHz: frequencyMHz, txHeightM: txHeightM, rxHeightM: rxHeightM)
    }

    private static func valid(_ frequency: Double, _ tx: Double, _ rx: Double) -> Bool {
        frequency.isFinite && frequency > 0 && tx.isFinite && rx.isFinite && tx >= 0 && rx >= 0
    }

    static func recalculate(_ terrain: TerrainProfile, frequencyMHz: Double,
                            txHeightM: Double, rxHeightM: Double) throws -> LineOfSightResult {
        let elevations = terrain.elevations
        let sampleCount = elevations.count
        guard sampleCount >= 2, elevations.allSatisfy(\.isFinite),
              valid(frequencyMHz, txHeightM, rxHeightM) else { throw LineOfSightError.invalidParameters }
        let totalDistance = GeoMath.distanceMeters(terrain.from, terrain.to)

        let txElevation = elevations.first ?? 0
        let rxElevation = elevations.last ?? 0
        let txTotalHeight = txElevation + txHeightM
        let rxTotalHeight = rxElevation + rxHeightM
        let frequencyGHz = frequencyMHz / 1000
        let kFactor = 4.0 / 3.0
        let effectiveEarthRadius = GeoMath.earthRadiusMeters * kFactor

        var samples: [LineOfSightSample] = []
        for i in 0..<sampleCount {
            let fraction = Double(i) / Double(sampleCount - 1)
            let d1 = totalDistance * fraction
            let d2 = totalDistance - d1
            let straightLineHeight = txTotalHeight + (rxTotalHeight - txTotalHeight) * fraction
            let curvatureBulge = (d1 * d2) / (2 * effectiveEarthRadius)
            let lineOfSightHeight = straightLineHeight - curvatureBulge

            let fresnelRadius: Double
            if d1 == 0 || d2 == 0 || frequencyGHz <= 0 {
                fresnelRadius = 0
            } else {
                let d1km = d1 / 1000, d2km = d2 / 1000
                fresnelRadius = 17.31 * sqrt((d1km * d2km) / (frequencyGHz * (d1km + d2km)))
            }

            samples.append(LineOfSightSample(
                fraction: fraction,
                distanceMeters: d1,
                groundElevationMeters: elevations[i],
                lineOfSightHeightMeters: lineOfSightHeight,
                fresnelRadiusMeters: fresnelRadius
            ))
        }
        return LineOfSightResult(terrain: terrain, samples: samples)
    }

    private static func fetchElevations(_ points: [CLLocationCoordinate2D], session: URLSession) async throws -> [Double] {
        let lats = points.map { String(format: "%.6f", $0.latitude) }.joined(separator: ",")
        let lons = points.map { String(format: "%.6f", $0.longitude) }.joined(separator: ",")
        guard var components = URLComponents(string: "https://api.open-meteo.com/v1/elevation") else {
            throw LineOfSightError.elevationFetchFailed
        }
        components.queryItems = [URLQueryItem(name: "latitude", value: lats), URLQueryItem(name: "longitude", value: lons)]
        guard let url = components.url else { throw LineOfSightError.elevationFetchFailed }

        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw LineOfSightError.elevationFetchFailed
        }
        struct ElevationResponse: Decodable { let elevation: [Double] }
        return try JSONDecoder().decode(ElevationResponse.self, from: data).elevation
    }
}
