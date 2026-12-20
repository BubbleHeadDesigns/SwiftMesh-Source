//
//  SunTimesTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

@Suite("SunTimes")
struct SunTimesTests {
    private let eastern = TimeZone(identifier: "America/New_York")!

    private func date(_ year: Int, _ month: Int, _ day: Int, in zone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 9))!
    }

    private func minutesOfDay(_ date: Date, in zone: TimeZone) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return parts.hour! * 60 + parts.minute!
    }

    @Test("East Tennessee on 2 Nov 2026: sunrise about 06:59, sunset about 17:39")
    func eastTennessee() throws {
        let times = SunTimes.times(on: date(2026, 11, 2, in: eastern), latitude: 35.6905, longitude: -84.0004, timeZone: eastern)
        let sunrise = try #require(times.sunrise)
        let sunset = try #require(times.sunset)
        #expect(abs(minutesOfDay(sunrise, in: eastern) - (6 * 60 + 59)) <= 3)
        #expect(abs(minutesOfDay(sunset, in: eastern) - (17 * 60 + 39)) <= 3)
    }

    @Test("days are longer in summer than in winter")
    func seasons() throws {
        func length(_ month: Int) throws -> TimeInterval {
            let times = SunTimes.times(on: date(2026, month, 21, in: eastern), latitude: 35.69, longitude: -84.0, timeZone: eastern)
            return try #require(times.sunset).timeIntervalSince(try #require(times.sunrise))
        }
        #expect(try length(6) > length(12) + 4 * 3600)
    }

    @Test("polar night and midnight sun have no sunrise or sunset")
    func polar() {
        let utc = TimeZone(identifier: "UTC")!
        let winter = SunTimes.times(on: date(2026, 12, 21, in: utc), latitude: 78.2, longitude: 15.6, timeZone: utc)
        let summer = SunTimes.times(on: date(2026, 6, 21, in: utc), latitude: 78.2, longitude: 15.6, timeZone: utc)
        #expect(winter == SunTimes.Times(sunrise: nil, sunset: nil))
        #expect(summer == SunTimes.Times(sunrise: nil, sunset: nil))
    }
}
