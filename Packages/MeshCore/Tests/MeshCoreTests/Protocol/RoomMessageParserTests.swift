import Foundation
@testable import MeshCore
import Testing

@Suite("Room Server message parser")
struct RoomMessageParserTests {
  private let roomPrefix = Data([0x10, 0x20, 0x30, 0x40, 0x50, 0x60])
  private let authorPrefix = Data([0xAA, 0xBB, 0xCC, 0xDD])

  @Test
  func `parses a legacy Room Server post`() {
    let event = Parsers.RoomMessage.parse(
      makePayload(includeV3Header: false),
      roomPublicKeyPrefix: roomPrefix
    )

    assertRoomMessage(event, expectedSNR: nil)
  }

  @Test
  func `parses a v3 Room Server post with signal metadata`() {
    let event = Parsers.RoomMessage.parse(
      makePayload(includeV3Header: true),
      roomPublicKeyPrefix: roomPrefix
    )

    assertRoomMessage(event, expectedSNR: -2.0)
  }

  @Test
  func `rejects a post for a different Room Server`() {
    let event = Parsers.RoomMessage.parse(
      makePayload(includeV3Header: false),
      roomPublicKeyPrefix: Data(repeating: 0xFF, count: 6)
    )

    guard case .parseFailure = event else {
      Issue.record("Expected a parse failure for a mismatched Room Server")
      return
    }
  }

  private func makePayload(includeV3Header: Bool) -> Data {
    var payload = Data()
    if includeV3Header {
      payload.append(UInt8(bitPattern: -8)) // -2 dB SNR, scaled by 4.
      payload.append(contentsOf: [0, 0])
    }
    payload.append(roomPrefix)
    payload.append(0x06)
    // Room posts are signed plain text (type 2); only that type carries
    // the 4-byte author prefix below.
    payload.append(MeshCoreSession.signedPlainTextType)
    payload.append(contentsOf: withUnsafeBytes(of: UInt32(1_704_067_200).littleEndian) { Array($0) })
    payload.append(authorPrefix)
    payload.append("Room test post".data(using: .utf8)!)
    return payload
  }

  private func assertRoomMessage(_ event: MeshEvent, expectedSNR: Double?) {
    guard case let .roomMessageReceived(message) = event else {
      Issue.record("Expected a Room Server message, got \(event)")
      return
    }

    #expect(message.roomPublicKeyPrefix == roomPrefix)
    #expect(message.authorPublicKeyPrefix == authorPrefix)
    #expect(message.pathLength == 0x06)
    #expect(message.textType == MeshCoreSession.signedPlainTextType)
    #expect(message.senderTimestamp == Date(timeIntervalSince1970: 1_704_067_200))
    #expect(message.text == "Room test post")
    #expect(message.snr == expectedSNR)
  }
}
