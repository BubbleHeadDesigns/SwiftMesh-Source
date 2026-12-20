import Foundation
import Testing
@testable import SwiftMesh

@Suite("MQTT framing and WatchCompass tests")
struct MQTTFramingAndCompassTests {

    @Test("Publish parse roundtrip")
    func publishParseRoundtrip() async throws {
        let topic = "test/topic"
        let payload = "hello"
        let packet = try MQTTClient.makePublishPacket(topic: topic, payload: payload, retain: false)
        let message = MQTTClient.parsePublish(packet)
        #expect(message?.topic == topic)
        #expect(String(data: message?.payload ?? Data(), encoding: .utf8) == payload)
    }

    // MARK: - WatchCompass edge cases

    @Test("Relative bearing wraps around -180..180")
    func relativeBearingWrap() async throws {
        let b1 = WatchCompass.relativeBearing(target: 350, heading: 10) // -20
        let b2 = WatchCompass.relativeBearing(target: 10, heading: 350) // 20
        #expect(b1 == -20)
        #expect(b2 == 20)
    }

    @Test("On target tolerance check at boundaries")
    func onTargetTolerance() async throws {
        let tol = WatchCompass.onTargetTolerance
        #expect(WatchCompass.isOnTarget(target: 0, heading: tol))
        #expect(WatchCompass.isOnTarget(target: 0, heading: -tol))
        #expect(!WatchCompass.isOnTarget(target: 0, heading: tol + 0.1))
    }

    @Test("encodeRemainingLength boundaries")
    func encodeRemainingLengthBoundaries() async throws {
        let values = [0, 127, 128, 16_383, 2_097_151, 268_435_455]
        for v in values {
            let encoded = MQTTClient.encodeRemainingLength(v)
            // Decode back using a tiny helper that mimics readPacket's varint
            var value = 0
            var multiplier = 1
            for byte in encoded {
                value += Int(byte & 0x7F) * multiplier
                multiplier *= 128
            }
            #expect(value == v)
        }
    }

    @Test("parseSubAck granted vs refused")
    func parseSubAckCases() async throws {
        // SUBACK: fixed header 0x90, remaining length 3, packetID 0x01 0x02, granted QoS0 (0x00)
        let granted = Data([0x90, 0x03, 0x01, 0x02, 0x00])
        let parsedGranted = MQTTClient.parseSubAck(granted)
        #expect(parsedGranted?.packetID == 0x0102)
        #expect(parsedGranted?.granted == true)
        // Refused: 0x80
        let refused = Data([0x90, 0x03, 0x01, 0x02, 0x80])
        let parsedRefused = MQTTClient.parseSubAck(refused)
        #expect(parsedRefused?.packetID == 0x0102)
        #expect(parsedRefused?.granted == false)
    }

    @Test("parsePublish with QoS 1 packet id skip")
    func parsePublishQoS1SkipsPacketID() async throws {
        // PUBLISH QoS1 (0x32), topic length 0x00 0x04 ("test"), packet ID 0x00 0x05, payload "hi"
        let packet: [UInt8] = [
            0x32, 0x0A, // fixed header + remaining length
            0x00, 0x04, 0x74, 0x65, 0x73, 0x74, // topic "test"
            0x00, 0x05, // packet id
            0x68, 0x69 // payload "hi"
        ]
        let message = MQTTClient.parsePublish(Data(packet))
        #expect(message?.topic == "test")
        #expect(String(data: message?.payload ?? Data(), encoding: .utf8) == "hi")
    }
}
