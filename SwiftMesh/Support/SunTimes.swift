//
//  SunTimes.swift
//  SwiftMesh
//
//  Sunrise and sunset for a place and day, for the Dashboard. Uses the
//  standard sunrise equation (solar transit, declination and hour angle,
//  with the usual −0.833° for refraction and the sun's radius); good to a
//  minute or two, which is all a glance needs.
//

import Foundation

enum SunTimes {
    struct Times: Equatable {
        /// Nil during polar night or midnight sun.
        let sunrise: Date?
        let sunset: Date?
    }

    /// - Parameters:
    ///   - date: Any moment on the day wanted, in `timeZone`.
    ///   - longitude: Degrees, east positive.
    static func times(on date: Date, latitude: Double, longitude: Double, timeZone: TimeZone = .current) -> Times {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date

        let julianDay = noon.timeIntervalSince1970 / 86_400 + 2_440_587.5
        let n = (julianDay - 2_451_545.0 + 0.0008).rounded()
        let meanSolarTime = n - longitude / 360

        let anomaly = (357.5291 + 0.98560028 * meanSolarTime).truncatingRemainder(dividingBy: 360)
        let m = radians(anomaly)
        let center = 1.9148 * sin(m) + 0.0200 * sin(2 * m) + 0.0003 * sin(3 * m)
        let eclipticLongitude = radians((anomaly + center + 180 + 102.9372).truncatingRemainder(dividingBy: 360))
        let transit = 2_451_545.0 + meanSolarTime + 0.0053 * sin(m) - 0.0069 * sin(2 * eclipticLongitude)

        let declination = asin(sin(eclipticLongitude) * sin(radians(23.4397)))
        let phi = radians(latitude)
        let cosHourAngle = (sin(radians(-0.833)) - sin(phi) * sin(declination)) / (cos(phi) * cos(declination))
        guard (-1...1).contains(cosHourAngle) else { return Times(sunrise: nil, sunset: nil) }
        let hourAngle = acos(cosHourAngle) * 180 / .pi

        func dateFromJulian(_ jd: Double) -> Date {
            Date(timeIntervalSince1970: (jd - 2_440_587.5) * 86_400)
        }
        return Times(
            sunrise: dateFromJulian(transit - hourAngle / 360),
            sunset: dateFromJulian(transit + hourAngle / 360)
        )
    }

    private static func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }
}
