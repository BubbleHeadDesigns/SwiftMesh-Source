//
//  LPPFormatting.swift
//  SwiftMesh
//
//  Display formatting for telemetry data points. The vendored package's
//  README shows `point.typeName`/`point.formattedValue`, but the shipped
//  `LPPDataPoint` doesn't have either (checked directly against
//  Packages/MeshCore/Sources/MeshCore/LPP/LPPDecoder.swift) — this fills
//  that gap locally instead.
//

import Foundation
import MeshCore

extension LPPSensorType {
    var displayName: String {
        switch self {
        case .digitalInput: "Digital In"
        case .digitalOutput: "Digital Out"
        case .analogInput: "Analog In"
        case .analogOutput: "Analog Out"
        case .genericSensor: "Sensor"
        case .illuminance: "Illuminance"
        case .presence: "Presence"
        case .temperature: "Temperature"
        case .humidity: "Humidity"
        case .accelerometer: "Accelerometer"
        case .barometer: "Barometer"
        case .voltage: "Voltage"
        case .current: "Current"
        case .frequency: "Frequency"
        case .percentage: "Percentage"
        case .altitude: "Altitude"
        case .load: "Load"
        case .concentration: "Concentration"
        case .power: "Power"
        case .distance: "Distance"
        case .energy: "Energy"
        case .direction: "Direction"
        case .unixTime: "Time"
        case .gyrometer: "Gyrometer"
        case .colour: "Colour"
        case .gps: "GPS"
        case .switchValue: "Switch"
        @unknown default: "Type \(rawValue)"
        }
    }
}

extension LPPValue {
    var formatted: String {
        switch self {
        case let .digital(value): value ? "On" : "Off"
        case let .integer(value): "\(value)"
        case let .float(value): String(format: "%.2f", value)
        case let .vector3(x, y, z): String(format: "(%.2f, %.2f, %.2f)", x, y, z)
        case let .gps(lat, lon, alt): String(format: "%.5f, %.5f @ %.0fm", lat, lon, alt)
        case let .rgb(r, g, b): String(format: "#%02X%02X%02X", r, g, b)
        case let .timestamp(date): date.formatted()
        }
    }
}

extension LPPDataPoint {
    var typeName: String { type.displayName }

    /// The value formatted for display, with a unit suffix where the sensor
    /// type implies an obvious one (the raw `LPPValue` case alone doesn't
    /// carry units, so this pairs it with `type`).
    var formattedValue: String {
        let base = value.formatted
        switch type {
        case .temperature: return "\(base) °C"
        case .humidity: return "\(base) %"
        case .barometer: return "\(base) hPa"
        case .voltage: return "\(base) V"
        case .current: return "\(base) A"
        case .frequency: return "\(base) Hz"
        case .percentage: return "\(base) %"
        case .altitude: return "\(base) m"
        case .load: return "\(base) kg"
        case .concentration: return "\(base) ppm"
        case .power: return "\(base) W"
        case .distance: return "\(base) m"
        case .energy: return "\(base) kWh"
        case .direction: return "\(base)°"
        case .illuminance: return "\(base) lx"
        case .gyrometer: return "\(base) °/s"
        default: return base
        }
    }
}
