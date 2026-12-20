//
//  LPPFormattingTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh
import MeshCore

@Suite("LPPFormatting")
struct LPPFormattingTests {
    @Test("every LPPSensorType case gets a specific display name, not the numeric fallback")
    func everySensorTypeHasADisplayName() {
        for type in LPPSensorType.allCases {
            #expect(!type.displayName.hasPrefix("Type "), "\(type) fell back to the numeric label")
        }
    }

    @Test("temperature formats with a unit suffix")
    func temperatureHasUnit() {
        let point = LPPDataPoint(channel: 1, type: .temperature, value: .float(21.5))
        #expect(point.formattedValue == "21.50 °C")
    }

    @Test("voltage formats with a unit suffix")
    func voltageHasUnit() {
        let point = LPPDataPoint(channel: 1, type: .voltage, value: .float(3.7))
        #expect(point.formattedValue == "3.70 V")
    }

    @Test("digital value formats as On/Off, not a unit-suffixed number")
    func digitalFormatsAsOnOff() {
        let point = LPPDataPoint(channel: 1, type: .digitalInput, value: .digital(true))
        #expect(point.formattedValue == "On")
    }

    @Test("GPS value formats latitude, longitude and altitude together")
    func gpsFormatsAllThreeComponents() {
        let point = LPPDataPoint(channel: 1, type: .gps, value: .gps(latitude: 37.7749, longitude: -122.4194, altitude: 15))
        #expect(point.formattedValue.contains("37.77490"))
        #expect(point.formattedValue.contains("-122.41940"))
        #expect(point.formattedValue.contains("15"))
    }

    @Test("rgb value formats as uppercase hex")
    func rgbFormatsAsHex() {
        let point = LPPDataPoint(channel: 1, type: .colour, value: .rgb(red: 255, green: 0, blue: 128))
        #expect(point.formattedValue == "#FF0080")
    }

    @Test("a sensor type with no obvious unit passes the value through unchanged")
    func genericSensorHasNoUnitSuffix() {
        let point = LPPDataPoint(channel: 1, type: .genericSensor, value: .float(42))
        #expect(point.formattedValue == "42.00")
    }
}
