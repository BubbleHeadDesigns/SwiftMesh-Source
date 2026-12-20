//
//  SecurityHardeningTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

@Suite("Security hardening")
struct SecurityHardeningTests {
    @Test("secret-bearing CLI commands are redacted in the console log")
    @MainActor
    func cliRedaction() {
        #expect(LocalNodeCLIService.redactedForLog("set wifi.pwd hunter2") == "set wifi.pwd ••••••")
        #expect(LocalNodeCLIService.redactedForLog("SET PASSWORD abc") == "SET PASSWORD ••••••")
        #expect(LocalNodeCLIService.redactedForLog("set guest.password x") == "set guest.password ••••••")
        #expect(LocalNodeCLIService.redactedForLog("get wifi.ssid") == "get wifi.ssid")
        #expect(LocalNodeCLIService.redactedForLog("set wifi.ssid Home") == "set wifi.ssid Home")
    }

    @Test("channel links need exactly a 16-byte key and a sane name")
    func channelLinkParsing() {
        let key = String(repeating: "ab", count: 16)
        #expect(ChannelLinkParsing.parse("meshcore://channel/Team/\(key)")?.name == "Team")
        #expect(ChannelLinkParsing.parse("meshcore://channel/My%20Team/\(key)")?.name == "My Team")
        #expect(ChannelLinkParsing.parse("meshcore://channel/Team/ab") == nil)
        #expect(ChannelLinkParsing.parse("meshcore://channel/Team/\(key)ab") == nil)
        #expect(ChannelLinkParsing.parse("meshcore://channel/%20/\(key)") == nil)
        #expect(ChannelLinkParsing.parse("meshcore://channel/\(String(repeating: "x", count: 33))/\(key)") == nil)
    }

    @Test("MQTT incoming packet cap is small")
    func mqttCap() {
        #expect(MQTTClient.maxIncomingPacketBytes == 65_536)
    }
}
