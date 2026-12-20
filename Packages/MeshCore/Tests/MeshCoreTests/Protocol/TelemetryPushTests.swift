import Foundation
import Testing
@testable import MeshCore

struct TelemetryPushTests {
  @Test
  func subscribePayloadUsesTheV118FieldOrder() {
    let payload = PacketBuilder.telemetrySubscribePayload(
      pushTag: Data([1, 2, 3, 4]),
      timeoutSeconds: 1_800,
      minDeltas: Data([0, LPPSensorType.temperature.rawValue, 0, 1])
    )

    #expect(Array(payload.prefix(4)) == [1, 2, 3, 4])
    #expect(payload.readUInt16LE(at: 4) == 1_800)
    #expect(payload[6] == 0)
    #expect(payload[7] == 4)
    #expect(Data(payload.dropFirst(8)) == Data([0, LPPSensorType.temperature.rawValue, 0, 1]))
  }

  @Test
  func directTelemetryPushPreservesSourcePrefixAndLPP() {
    let packet = Data([0x8B, 0x00, 1, 2, 3, 4, 5, 6, 0, LPPSensorType.temperature.rawValue, 0x00, 0xFA])

    guard case let .telemetryResponse(response) = PacketParser.parse(packet) else {
      Issue.record("Expected telemetry response")
      return
    }

    #expect(response.publicKeyPrefix == Data([1, 2, 3, 4, 5, 6]))
    #expect(response.rawData == Data([0, LPPSensorType.temperature.rawValue, 0, 0xFA]))
    #expect(response.isPush == false)
  }

  @Test
  func companionForwardedPushKeepsTheSubscriptionTagAndPayload() {
    let packet = Data([0x8C, 0x00, 1, 2, 3, 4, 0x78, 0x56, 0x34, 0x12, 0, LPPSensorType.voltage.rawValue, 0x00, 0x64])

    guard case let .binaryResponse(tag, data) = PacketParser.parse(packet) else {
      Issue.record("Expected binary response")
      return
    }

    #expect(tag == Data([1, 2, 3, 4]))
    #expect(data == Data([0x78, 0x56, 0x34, 0x12, 0, LPPSensorType.voltage.rawValue, 0, 0x64]))
  }
}
