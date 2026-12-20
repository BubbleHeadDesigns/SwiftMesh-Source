//
//  TelemetryPushDeltas.swift
//  SwiftMesh
//
//  The `min_deltas` of a telemetry push subscription (REQ_TYPE_SUBSCRIBE):
//  per field, LPP channel, type, then the smallest change that should
//  trigger a push, encoded like the field's value (big-endian, times the
//  type's multiplier). The node compares once a minute and has room for
//  14 bytes (ClientACL.h). Verified against the v1.19.0 source:
//  - repeaters accept subscriptions from a read-only or admin login
//    (simple_repeater/MyMesh.cpp, PR #3892);
//  - a sensor reads an LPP_GPS entry as a movement distance: the first 4
//    of its 9 bytes are an LPP_DISTANCE value (0.001 m units), the rest
//    unused (simple_sensor/SensorMesh.cpp, PR #3936). Repeaters don't
//    have that special case, so GPS is never subscribed there.
//

import Foundation
import MeshCore

enum TelemetryPushDeltas {
    enum Target {
        case sensor
        case repeater
    }

    static let capacity = 14

    /// - Parameter movementMeters: For a sensor with GPS, push when it has
    ///   moved at least this far; nil leaves GPS out.
    static func encode(_ points: [LPPDataPoint], target: Target, movementMeters: Double? = nil) -> Data {
        var result = Data()
        // GPS first when tracking movement: at 11 bytes it only fits if
        // it goes before the other fields.
        if target == .sensor, let movementMeters, let gps = points.first(where: { $0.type == .gps }) {
            result.append(gps.channel)
            result.append(gps.type.rawValue)
            result.append(bigEndian(UInt32(max(0, movementMeters * 1000).rounded()), size: 4))
            result.append(contentsOf: repeatElement(UInt8(0), count: gps.type.dataSize - 4))
        }
        for point in points where point.type != .gps {
            let bytes = 2 + point.type.dataSize
            guard result.count + bytes <= capacity else { break }
            result.append(point.channel)
            result.append(point.type.rawValue)
            result.append(threshold(for: point.type, target: target))
        }
        return result
    }

    /// Zero means "any change", which suits a sensor someone chose to
    /// watch. A repeater's battery voltage and chip temperature wobble
    /// constantly, so zero there pushed nearly every minute.
    private static func threshold(for type: LPPSensorType, target: Target) -> Data {
        guard target == .repeater else { return Data(repeating: 0, count: type.dataSize) }
        switch type {
        case .voltage: return bigEndian(5, size: 2)       // 0.05 V (0.01 V units)
        case .temperature: return bigEndian(10, size: 2)  // 1.0 °C (0.1 °C units)
        default: return Data(repeating: 0, count: type.dataSize)
        }
    }

    private static func bigEndian(_ value: UInt32, size: Int) -> Data {
        Data((0..<size).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * UInt32($0))) })
    }
}
