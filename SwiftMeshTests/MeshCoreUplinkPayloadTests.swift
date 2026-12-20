//
//  MeshCoreUplinkPayloadTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
import MeshCore
@testable import SwiftMesh

struct MeshCoreUplinkPayloadTests {
    private let publicKey = Data(repeating: 0xAB, count: 32)

    private func object(_ json: String) throws -> [String: String] {
        try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String])
    }

    @Test func packetCarriesTheLoggerFields() throws {
        let data = ParsedRxLogData(
            snr: 6.25, rssi: -91, rawPayload: Data([0x15, 0x02, 0xC2, 0xE2, 0x01]),
            routeType: .direct, payloadType: .groupText, payloadVersion: 0,
            payloadTypeBits: 5, transportCode: nil,
            pathLength: 2, pathNodes: [0xC2, 0xE2], packetPayload: Data([0x01])
        )
        let packet = LiveTraffic.Packet(receivedAt: Date(timeIntervalSince1970: 1_700_000_000), data: data)
        let fields = try object(MeshCoreUplinkPayload.packet(packet, nodeName: "Base", publicKey: publicKey))

        #expect(fields["origin"] == "Base")
        #expect(fields["origin_id"] == publicKey.hexString.uppercased())
        #expect(fields["type"] == "PACKET")
        #expect(fields["direction"] == "rx")
        #expect(fields["route"] == "D")
        #expect(fields["packet_type"] == "5")
        #expect(fields["len"] == "5")
        #expect(fields["payload_len"] == "1")
        #expect(fields["raw"] == "1502C2E201")
        #expect(fields["SNR"] == "6")
        #expect(fields["RSSI"] == "-91")
        #expect(fields["path"] == "C2 -> E2")
        #expect(fields["hash"] == nil)
        #expect(fields["timestamp"]?.hasSuffix("+00:00") == true)
    }

    @Test func floodRoutesAreF() throws {
        let data = ParsedRxLogData(
            snr: nil, rssi: nil, rawPayload: Data([0x11]), routeType: .tcFlood, payloadType: .advert,
            payloadVersion: 0, payloadTypeBits: 4, transportCode: nil,
            pathLength: 0, pathNodes: [], packetPayload: Data()
        )
        let fields = try object(MeshCoreUplinkPayload.packet(.init(receivedAt: .now, data: data), nodeName: "Base", publicKey: publicKey))
        #expect(fields["route"] == "F")
        #expect(fields["path"] == nil)
        #expect(fields["SNR"] == nil)
    }

    @Test func statusReportsOnlineAndOffline() throws {
        let node = MeshCoreUplinkPayload.Node(name: "Base", publicKey: publicKey, radio: "910.525,62.5,7,5", model: "Heltec V3", firmwareVersion: "v1.9.1")
        let online = try object(MeshCoreUplinkPayload.status(online: true, node: node))
        let offline = try object(MeshCoreUplinkPayload.status(online: false, node: node))
        #expect(online["status"] == "online")
        #expect(online["origin"] == "Base")
        #expect(online["origin_id"] == publicKey.hexString.uppercased())
        #expect(online["radio"] == "910.525,62.5,7,5")
        #expect(online["model"] == "Heltec V3")
        #expect(online["firmware_version"] == "v1.9.1")
        #expect(online["client_version"]?.hasPrefix("SwiftMesh/") == true)
        #expect(offline["status"] == "offline")
    }

    @Test func iataCodesAreThreeUppercaseLettersOrTest() {
        #expect(MeshCoreBrokerSettingsStore.isValidIATA("DEN"))
        #expect(MeshCoreBrokerSettingsStore.isValidIATA("test"))
        #expect(!MeshCoreBrokerSettingsStore.isValidIATA("den"))
        #expect(!MeshCoreBrokerSettingsStore.isValidIATA("DENV"))
        #expect(!MeshCoreBrokerSettingsStore.isValidIATA(""))
    }

    @Test func connectPacketCarriesARetainedWill() throws {
        let packet = try MQTTClient.makeConnectPacket(
            clientID: "c", username: "u", password: "p", keepAliveSeconds: 30,
            will: MQTTClient.Will(topic: "t", payload: "off", retain: true)
        )
        // Fixed header (2) + "MQTT" string (6) + level (1), then flags.
        let flags = packet[9]
        #expect(flags & 0x04 != 0)   // will
        #expect(flags & 0x20 != 0)   // will retain
        #expect(flags & 0x18 == 0)   // will QoS 0
        #expect(flags & 0xC0 == 0xC0) // username + password
        // Payload order: client ID, will topic, will message, username, password.
        let payload = packet.suffix(from: 12)
        let expected = try [MQTTClient.encodeString("c"), MQTTClient.encodeString("t"), MQTTClient.encodeString("off"),
                            MQTTClient.encodeString("u"), MQTTClient.encodeString("p")].reduce(Data(), +)
        #expect(Data(payload) == expected)
    }
}
