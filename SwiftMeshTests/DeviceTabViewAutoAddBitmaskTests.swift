//
//  DeviceTabViewAutoAddBitmaskTests.swift
//  SwiftMeshTests
//
//  Regression coverage for the bitwise OR-ing that turns "Auto-Add
//  Contacts" section toggles into AutoAddConfig's wire-format bitmask
//  (DeviceTabView.autoAddBitmask) — a bit dropped or swapped here would
//  silently persist the wrong auto-add policy to the device with nothing
//  in a screenshot to catch it.
//

import Testing
import MeshCore
@testable import SwiftMesh

@Suite("DeviceTabView.autoAddBitmask")
@MainActor
struct DeviceTabViewAutoAddBitmaskTests {
    @Test("all toggles off produces an empty bitmask")
    func allOffIsZero() {
        let bitmask = DeviceTabView.autoAddBitmask(
            contacts: false, repeaters: false, roomServers: false, sensors: false, overwriteOldest: false
        )
        #expect(bitmask == 0)
    }

    @Test("each toggle sets exactly its own documented bit")
    func eachToggleSetsItsOwnBit() {
        #expect(
            DeviceTabView.autoAddBitmask(contacts: true, repeaters: false, roomServers: false, sensors: false, overwriteOldest: false)
                == AutoAddConfig.contactsBit
        )
        #expect(
            DeviceTabView.autoAddBitmask(contacts: false, repeaters: true, roomServers: false, sensors: false, overwriteOldest: false)
                == AutoAddConfig.repeatersBit
        )
        #expect(
            DeviceTabView.autoAddBitmask(contacts: false, repeaters: false, roomServers: true, sensors: false, overwriteOldest: false)
                == AutoAddConfig.roomServersBit
        )
        #expect(
            DeviceTabView.autoAddBitmask(contacts: false, repeaters: false, roomServers: false, sensors: true, overwriteOldest: false)
                == AutoAddConfig.sensorsBit
        )
        #expect(
            DeviceTabView.autoAddBitmask(contacts: false, repeaters: false, roomServers: false, sensors: false, overwriteOldest: true)
                == AutoAddConfig.overwriteOldestBit
        )
    }

    @Test("bit constants match the firmware's wire values")
    func bitConstantsMatchWireValues() {
        // Literal values, not the constants themselves: comparing the
        // function's output to the same constants it ORs together can't
        // catch a wrong constant.
        #expect(AutoAddConfig.overwriteOldestBit == 0x01)
        #expect(AutoAddConfig.contactsBit == 0x02)
        #expect(AutoAddConfig.repeatersBit == 0x04)
        #expect(AutoAddConfig.roomServersBit == 0x08)
        #expect(AutoAddConfig.sensorsBit == 0x10)
        #expect(DeviceTabView.autoAddBitmask(
            contacts: true, repeaters: true, roomServers: true, sensors: true, overwriteOldest: true
        ) == 0x1F)
        #expect(DeviceTabView.autoAddBitmask(
            contacts: true, repeaters: false, roomServers: true, sensors: false, overwriteOldest: false
        ) == 0x0A)
    }

    @Test("all toggles on ORs together every bit with none dropped")
    func allOnCombinesEveryBit() {
        let bitmask = DeviceTabView.autoAddBitmask(
            contacts: true, repeaters: true, roomServers: true, sensors: true, overwriteOldest: true
        )
        let expected = AutoAddConfig.contactsBit | AutoAddConfig.repeatersBit | AutoAddConfig.roomServersBit
            | AutoAddConfig.sensorsBit | AutoAddConfig.overwriteOldestBit
        #expect(bitmask == expected)
    }

    @Test("round-trips through AutoAddConfig's own bit-test convention")
    func roundTripsThroughDecode() {
        let bitmask = DeviceTabView.autoAddBitmask(
            contacts: true, repeaters: false, roomServers: true, sensors: false, overwriteOldest: true
        )
        #expect(bitmask & AutoAddConfig.contactsBit != 0)
        #expect(bitmask & AutoAddConfig.repeatersBit == 0)
        #expect(bitmask & AutoAddConfig.roomServersBit != 0)
        #expect(bitmask & AutoAddConfig.sensorsBit == 0)
        #expect(bitmask & AutoAddConfig.overwriteOldestBit != 0)
    }
}
