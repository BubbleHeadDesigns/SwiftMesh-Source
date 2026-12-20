//
//  MGRSFormatter.swift
//  SwiftMesh
//
//  Local WGS84 latitude/longitude to MGRS conversion for map and SAR use.
//  This intentionally has no mesh protocol dependency: it formats an
//  existing coordinate and never changes or transmits it.
//

import Foundation
import CoreLocation

enum MGRSFormatter {
    /// Returns a one-meter MGRS coordinate. MGRS is defined for UTM latitude
    /// bands C through X, so polar coordinates outside -80...84 are omitted.
    static func coordinateString(for coordinate: CLLocationCoordinate2D) -> String? {
        guard CLLocationCoordinate2DIsValid(coordinate),
              (-80...84).contains(coordinate.latitude),
              (-180...180).contains(coordinate.longitude) else {
            return nil
        }

        let zone = utmZone(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let band = latitudeBand(for: coordinate.latitude)
        let utm = utmCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude, zone: zone)
        let column = Array(columnLetters(for: zone))[max(0, min(7, Int(utm.easting / 100_000) - 1))]
        let row = Array(rowLetters(for: zone))[Int(utm.northing / 100_000) % 20]
        let easting = Int(utm.easting).quotientAndRemainder(dividingBy: 100_000).remainder
        let northing = Int(utm.northing).quotientAndRemainder(dividingBy: 100_000).remainder

        return String(format: "%02d", zone)
            + String(band)
            + String(column)
            + String(row)
            + String(format: "%05d%05d", easting, northing)
    }

    private static func latitudeBand(for latitude: Double) -> Character {
        let bands = Array("CDEFGHJKLMNPQRSTUVWX")
        let index = max(0, min(bands.count - 1, Int(floor((latitude + 80) / 8))))
        return bands[index]
    }

    private static func utmZone(latitude: Double, longitude: Double) -> Int {
        if (56..<64).contains(latitude), (3..<12).contains(longitude) { return 32 }
        if (72..<84).contains(latitude) {
            switch longitude {
            case 0..<9: return 31
            case 9..<21: return 33
            case 21..<33: return 35
            case 33..<42: return 37
            default: break
            }
        }
        return max(1, min(60, Int(floor((longitude + 180) / 6)) + 1))
    }

    private static func columnLetters(for zone: Int) -> String {
        ["ABCDEFGH", "JKLMNPQR", "STUVWXYZ"][(zone - 1) % 3]
    }

    private static func rowLetters(for zone: Int) -> String {
        zone.isMultiple(of: 2) ? "FGHJKLMNPQRSTUVABCDE" : "ABCDEFGHJKLMNPQRSTUV"
    }

    private static func utmCoordinate(latitude: Double, longitude: Double, zone: Int) -> (easting: Double, northing: Double) {
        let semiMajorAxis = 6_378_137.0
        let eccentricitySquared = 0.00669438
        let scaleFactor = 0.9996
        let latitudeRadians = latitude * .pi / 180
        let centralMeridianRadians = ((Double(zone - 1) * 6) - 180 + 3) * .pi / 180
        let longitudeRadians = longitude * .pi / 180
        let eccentricityPrimeSquared = eccentricitySquared / (1 - eccentricitySquared)
        let sine = sin(latitudeRadians)
        let cosine = cos(latitudeRadians)
        let tangent = tan(latitudeRadians)
        let radius = semiMajorAxis / sqrt(1 - eccentricitySquared * sine * sine)
        let tangentSquared = tangent * tangent
        let curvature = eccentricityPrimeSquared * cosine * cosine
        let delta = cosine * (longitudeRadians - centralMeridianRadians)
        let meridionalArc = semiMajorAxis * (
            (1 - eccentricitySquared / 4 - 3 * pow(eccentricitySquared, 2) / 64 - 5 * pow(eccentricitySquared, 3) / 256) * latitudeRadians
                - (3 * eccentricitySquared / 8 + 3 * pow(eccentricitySquared, 2) / 32 + 45 * pow(eccentricitySquared, 3) / 1024) * sin(2 * latitudeRadians)
                + (15 * pow(eccentricitySquared, 2) / 256 + 45 * pow(eccentricitySquared, 3) / 1024) * sin(4 * latitudeRadians)
                - (35 * pow(eccentricitySquared, 3) / 3072) * sin(6 * latitudeRadians)
        )
        let easting = scaleFactor * radius * (
            delta + (1 - tangentSquared + curvature) * pow(delta, 3) / 6
                + (5 - 18 * tangentSquared + tangentSquared * tangentSquared + 72 * curvature - 58 * eccentricityPrimeSquared) * pow(delta, 5) / 120
        ) + 500_000
        var northing = scaleFactor * (
            meridionalArc + radius * tangent * (
                pow(delta, 2) / 2
                    + (5 - tangentSquared + 9 * curvature + 4 * curvature * curvature) * pow(delta, 4) / 24
                    + (61 - 58 * tangentSquared + tangentSquared * tangentSquared + 600 * curvature - 330 * eccentricityPrimeSquared) * pow(delta, 6) / 720
            )
        )
        if latitude < 0 { northing += 10_000_000 }
        return (easting, northing)
    }
}
