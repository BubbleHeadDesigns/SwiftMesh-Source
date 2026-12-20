import Foundation
@testable import MeshCore
import Testing

@Suite("RemoteCLI")
struct RemoteCLITests {
  @Test
  func `remoteCLI flag is bit 4`() {
    #expect(ContactFlags.remoteCLI.rawValue == 0x10)
    #expect(!ContactFlags.telemetryAll.contains(.remoteCLI))
    var flags: ContactFlags = [.favorite, .telemetryBase]
    flags.insert(.remoteCLI)
    #expect(flags.rawValue == 0x13)
  }

  @Test
  func `sendCLICommand uses text type 3 and a 6-byte key prefix`() {
    let key = Data((0..<32).map { UInt8($0) })
    let packet = PacketBuilder.sendCLICommand(
      to: key,
      command: "ver",
      timestamp: Date(timeIntervalSince1970: 0x01020304)
    )
    #expect(packet[0] == CommandCode.sendMessage.rawValue)
    #expect(packet[1] == 0x03, "TXT_TYPE_CLI_COMMAND")
    #expect(packet[2] == 0x00, "attempt")
    #expect(Data(packet[3..<7]) == Data([0x04, 0x03, 0x02, 0x01]), "little-endian timestamp")
    #expect(Data(packet[7..<13]) == key.prefix(6))
    #expect(String(decoding: packet[13...], as: UTF8.self) == "ver")
  }
}
