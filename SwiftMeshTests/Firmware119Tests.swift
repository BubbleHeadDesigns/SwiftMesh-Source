//
//  Firmware119Tests.swift
//  SwiftMeshTests
//
//  CLI reply parsing, telemetry-push minimum deltas and mDNS TXT reading
//  for the MeshCore v1.19 features. Expected bytes and strings come from
//  the v1.19.0 firmware source (see each type's header).
//

import Testing
import Foundation
import MeshCore
@testable import SwiftMesh

@Suite("Firmware 1.19 support")
@MainActor
struct Firmware119Tests {
    @Test("get replies, errors and unsupported commands are told apart")
    func replies() {
        #expect(NodeCLIReply.value("> on") == "on")
        #expect(NodeCLIReply.value("> MeshCore-Base") == "MeshCore-Base")
        #expect(NodeCLIReply.value("OK") == nil)
        #expect(NodeCLIReply.isError("Error: unsupported"))
        #expect(NodeCLIReply.isError("Err - unknown region"))
        #expect(NodeCLIReply.isError("Unknown command"))
        #expect(NodeCLIReply.isError("unknown config: buzzer"))
        #expect(!NodeCLIReply.isError("OK - multiplier set to 1.250"))
        #expect(NodeCLIReply.isUnsupported("Error, gps provider not found"))
        #expect(NodeCLIReply.isUnsupported("Unknown command"))
        #expect(!NodeCLIReply.isUnsupported("Error, must differ from admin and guest passwords"))
    }

    @Test("GPS period and time zone values parse")
    func gpsAndTimeZone() {
        #expect(NodeCLIReply.gpsPeriodSeconds("> 0 (continuous)") == 0)
        #expect(NodeCLIReply.gpsPeriodSeconds("> 3600") == 3600)
        #expect(NodeCLIReply.hours("> 5.5") == 5.5)
        #expect(NodeCLIReply.hours("> -3.75") == -3.75)
        #expect(NodeCLIReply.durationArgument(seconds: 0) == "0")
        #expect(NodeCLIReply.durationArgument(seconds: 900) == "15m")
        #expect(NodeCLIReply.durationArgument(seconds: 86_400) == "1d")
        #expect(NodeCLIReply.durationArgument(seconds: 90) == "90")
        #expect(CompanionHardwareSettings.hoursArgument(5.5) == "5.5")
        #expect(CompanionHardwareSettings.hoursArgument(-12) == "-12")
        #expect(CompanionHardwareSection.utcLabel(5.75) == "UTC+5:45")
        #expect(CompanionHardwareSection.utcLabel(-3.5) == "UTC−3:30")
    }

    private func point(_ channel: UInt8, _ type: LPPSensorType, _ value: LPPValue) -> LPPDataPoint {
        LPPDataPoint(channel: channel, type: type, value: value)
    }

    @Test("repeaters get voltage and temperature thresholds; sensors any change")
    func repeaterThresholds() {
        let points = [point(1, .voltage, .float(4.1)), point(1, .temperature, .float(21.5))]
        let repeater = TelemetryPushDeltas.encode(points, target: .repeater)
        #expect(Array(repeater) == [1, 116, 0x00, 0x05, 1, 103, 0x00, 0x0A])
        let sensor = TelemetryPushDeltas.encode(points, target: .sensor)
        #expect(Array(sensor) == [1, 116, 0, 0, 1, 103, 0, 0])
    }

    @Test("GPS movement goes first as a 4-byte distance in millimetres, sensors only")
    func gpsMovement() {
        let points = [
            point(1, .voltage, .float(3.9)),
            point(2, .gps, .gps(latitude: 35, longitude: -84, altitude: 300)),
        ]
        let tracked = TelemetryPushDeltas.encode(points, target: .sensor, movementMeters: 100)
        // 100 m = 100000 mm = 0x000186A0, then 5 unused bytes; voltage
        // (4 more bytes) no longer fits in 14.
        #expect(Array(tracked) == [2, 136, 0x00, 0x01, 0x86, 0xA0, 0, 0, 0, 0, 0])
        let untracked = TelemetryPushDeltas.encode(points, target: .sensor)
        #expect(Array(untracked) == [1, 116, 0, 0])
        let repeater = TelemetryPushDeltas.encode(points, target: .repeater, movementMeters: 100)
        #expect(!repeater.contains(136))
    }

    @Test("mDNS TXT records name the companion")
    func discoveredTXT() {
        let companion = DiscoveredCompanion(serviceName: "meshcore_base", txt: ["node-name": "Base", "firmware-version": "v1.19.0"])
        #expect(companion.displayName == "Base")
        #expect(companion.firmwareVersion == "v1.19.0")
        let bare = DiscoveredCompanion(serviceName: "meshcore_x", txt: ["node-name": ""])
        #expect(bare.displayName == "meshcore_x")
    }
}
