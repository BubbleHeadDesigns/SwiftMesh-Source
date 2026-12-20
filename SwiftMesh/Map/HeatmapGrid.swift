//
//  HeatmapGrid.swift
//  SwiftMesh
//
//  Buckets raw HeatmapSample rows into a coarse grid for rendering. A busy
//  channel can produce thousands of samples; drawing one shape per sample
//  would be both visually noisy and slow, so nearby samples are merged into
//  one cell colored by their average SNR.
//

import Foundation
import CoreLocation

enum HeatmapGrid {
    /// ~44m per cell near the equator (111,320m per degree of latitude,
    /// used for both axes rather than correcting longitude by cos(lat) —
    /// precise enough for a local coverage overview, not a survey tool).
    private static let cellSizeDegrees = 0.0004

    struct Cell: Identifiable {
        let id: String
        let coordinate: CLLocationCoordinate2D
        let averageSNR: Double
        let sampleCount: Int
    }

    static func cells(from samples: [HeatmapSample]) -> [Cell] {
        guard !samples.isEmpty else { return [] }
        var buckets: [String: (latSum: Double, lonSum: Double, snrSum: Double, count: Int)] = [:]
        for sample in samples {
            let latIndex = Int((sample.latitude / cellSizeDegrees).rounded())
            let lonIndex = Int((sample.longitude / cellSizeDegrees).rounded())
            let key = "\(latIndex):\(lonIndex)"
            var bucket = buckets[key] ?? (0, 0, 0, 0)
            bucket.latSum += sample.latitude
            bucket.lonSum += sample.longitude
            bucket.snrSum += sample.snr
            bucket.count += 1
            buckets[key] = bucket
        }
        return buckets.map { key, bucket in
            let count = Double(bucket.count)
            return Cell(
                id: key,
                coordinate: CLLocationCoordinate2D(latitude: bucket.latSum / count, longitude: bucket.lonSum / count),
                averageSNR: bucket.snrSum / count,
                sampleCount: bucket.count
            )
        }
    }
}
