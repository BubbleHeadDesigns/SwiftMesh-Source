//
//  MQTTClientTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

@Suite("MQTTClient packet encoding")
struct MQTTClientTests {
    // MARK: - Remaining length (MQTT 3.1.1 variable-byte integer)

    @Test("encodes zero as a single zero byte")
    func remainingLengthZero() {
        #expect(MQTTClient.encodeRemainingLength(0) == Data([0x00]))
    }

    @Test("encodes a single-byte value below the continuation threshold")
    func remainingLengthSingleByte() {
        #expect(MQTTClient.encodeRemainingLength(127) == Data([0x7F]))
    }

    @Test("127 to 128 crosses into a second byte with the continuation bit set")
    func remainingLengthCrossesToTwoBytes() {
        #expect(MQTTClient.encodeRemainingLength(128) == Data([0x80, 0x01]))
    }

    @Test("matches the MQTT spec's own worked example for 16384")
    func remainingLengthSpecExample() {
        // OASIS MQTT 3.1.1 spec, section 2.2.3, Table 2.4.
        #expect(MQTTClient.encodeRemainingLength(16_384) == Data([0x80, 0x80, 0x01]))
    }

    @Test("largest length the one-to-four-byte encoding supports")
    func remainingLengthMaxFourBytes() {
        #expect(MQTTClient.encodeRemainingLength(268_435_455) == Data([0xFF, 0xFF, 0xFF, 0x7F]))
    }

    // MARK: - String encoding (2-byte big-endian length prefix + UTF-8)

    @Test("prefixes UTF-8 bytes with a 2-byte big-endian length")
    func encodeStringPrefixesLength() throws {
        let encoded = try MQTTClient.encodeString("MQTT")
        #expect(encoded == Data([0x00, 0x04]) + Data("MQTT".utf8))
    }

    @Test("empty string encodes to just a zero-length prefix")
    func encodeStringEmpty() throws {
        let encoded = try MQTTClient.encodeString("")
        #expect(encoded == Data([0x00, 0x00]))
    }

    @Test("multi-byte UTF-8 characters count bytes, not characters, in the length prefix")
    func encodeStringMultibyte() throws {
        let encoded = try MQTTClient.encodeString("é") // 2 UTF-8 bytes, 1 character
        #expect(encoded == Data([0x00, 0x02]) + Data("é".utf8))
    }

    // MARK: - CONNECT packet

    @Test("CONNECT packet starts with the fixed header byte for CONNECT")
    func connectPacketFixedHeader() throws {
        let packet = try MQTTClient.makeConnectPacket(
            clientID: "swiftmesh-test", username: nil, password: nil, keepAliveSeconds: 60
        )
        #expect(packet.first == 0x10)
    }

    @Test("CONNECT flags byte sets clean-session, and username/password bits only when present")
    func connectPacketFlags() throws {
        let noCreds = try MQTTClient.makeConnectPacket(
            clientID: "id", username: nil, password: nil, keepAliveSeconds: 60
        )
        let withCreds = try MQTTClient.makeConnectPacket(
            clientID: "id", username: "user", password: "pass", keepAliveSeconds: 60
        )
        // Variable header layout: [protocol name (6 bytes)][level (1)][flags (1)][keep-alive (2)].
        // Fixed header is 2 bytes (type + 1-byte remaining length, since this
        // packet is well under 128 bytes), so flags sits at offset 2+6+1 = 9.
        let flagsOffset = 9
        #expect(noCreds[noCreds.startIndex + flagsOffset] == 0x02)
        #expect(withCreds[withCreds.startIndex + flagsOffset] == 0x02 | 0x80 | 0x40)
    }

    @Test("CONNECT payload contains the client ID as a length-prefixed string")
    func connectPacketContainsClientID() throws {
        let packet = try MQTTClient.makeConnectPacket(
            clientID: "swiftmesh-abc123", username: nil, password: nil, keepAliveSeconds: 60
        )
        let expectedClientIDField = try MQTTClient.encodeString("swiftmesh-abc123")
        #expect(packet.range(of: expectedClientIDField) != nil)
    }

    @Test("CONNECT keep-alive is encoded big-endian")
    func connectPacketKeepAlive() throws {
        let packet = try MQTTClient.makeConnectPacket(
            clientID: "id", username: nil, password: nil, keepAliveSeconds: 300
        )
        // Keep-alive is the last 2 bytes of the variable header, at offset
        // 2 (fixed header) + 6 (protocol name) + 1 (level) + 1 (flags) = 10.
        let offset = packet.startIndex + 10
        let highByte = packet[offset]
        let lowByte = packet[offset + 1]
        #expect(UInt16(highByte) << 8 | UInt16(lowByte) == 300)
    }

    // MARK: - PUBLISH packet

    @Test("PUBLISH fixed header is QoS 0 with no retain flag by default")
    func publishPacketFixedHeaderNoRetain() throws {
        let packet = try MQTTClient.makePublishPacket(topic: "swiftmesh/status", payload: "online", retain: false)
        #expect(packet.first == 0x30)
    }

    @Test("PUBLISH fixed header sets the retain bit when asked")
    func publishPacketFixedHeaderRetain() throws {
        let packet = try MQTTClient.makePublishPacket(topic: "swiftmesh/status", payload: "online", retain: true)
        #expect(packet.first == 0x31)
    }

    @Test("PUBLISH contains the topic and payload bytes, with no packet identifier for QoS 0")
    func publishPacketContainsTopicAndPayload() throws {
        let packet = try MQTTClient.makePublishPacket(topic: "swiftmesh/battery_mv", payload: "3700", retain: true)
        let expectedTopicField = try MQTTClient.encodeString("swiftmesh/battery_mv")
        #expect(packet.range(of: expectedTopicField) != nil)
        #expect(packet.range(of: Data("3700".utf8)) != nil)
        // Fixed header (1) + remaining-length (1, since this is well under
        // 128 bytes) + topic field + payload should account for every byte.
        #expect(packet.count == 2 + expectedTopicField.count + 4)
    }
}

extension MQTTClientTests {
    @Test func retainedBatteryIsClearedWithoutAConnectedReading() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for snapshot in [RadioSnapshot(connected: false, level: 3920, timestamp: now),
                         RadioSnapshot(connected: true, level: nil, timestamp: nil),
                         RadioSnapshot(connected: true, level: 0, timestamp: now),
                         RadioSnapshot(connected: true, level: 3920, timestamp: nil)] {
            let fields = Dictionary(uniqueKeysWithValues: snapshot.mqttFields(unread: 3))
            #expect(fields["battery_mv"] == "")
            #expect(fields["battery_observed_at"] == "")
            #expect(fields["status"] == (snapshot.connected ? "online" : "offline"))
            #expect(fields["unread_count"] == "3")
        }
    }

    @Test func publishingDoesNotChangeObservationTime() {
        let snapshot = RadioSnapshot(connected: true, level: 3920, timestamp: Date(timeIntervalSince1970: 1_800_000_000.7))
        for unread in [8, 0] {
            let fields = Dictionary(uniqueKeysWithValues: snapshot.mqttFields(unread: unread))
            #expect(fields["battery_mv"] == "3920")
            #expect(fields["battery_observed_at"] == "1800000000")
            #expect(fields["unread_count"] == String(unread))
        }
    }
}
