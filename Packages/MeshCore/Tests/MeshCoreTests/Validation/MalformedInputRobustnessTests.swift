import Foundation
@testable import MeshCore
import Testing

/// Everything the radio (or anything impersonating it over BLE, serial or
/// TCP) sends goes through `PacketParser.parse`. A truncated or garbage
/// frame must come back as some event, usually `.parseFailure`, and never
/// trap on an out-of-range read.
@Suite("Malformed input robustness")
struct MalformedInputRobustnessTests {
  /// Small deterministic generator so failures reproduce exactly.
  private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  @Test
  func `every response code survives every truncation of a random payload`() {
    var rng = SeededGenerator(state: 0x5EED)
    for code in 0...255 {
      let payload = (0..<160).map { _ in UInt8.random(in: 0...255, using: &rng) }
      for length in 0...payload.count {
        _ = PacketParser.parse(Data([UInt8(code)] + payload.prefix(length)))
      }
    }
  }

  @Test
  func `all-zero and all-0xFF payloads don't trap`() {
    for code in 0...255 {
      for length in [0, 1, 2, 3, 4, 7, 8, 31, 32, 33, 63, 64, 65, 99, 100, 147, 148, 200] {
        _ = PacketParser.parse(Data([UInt8(code)] + Array(repeating: 0x00, count: length)))
        _ = PacketParser.parse(Data([UInt8(code)] + Array(repeating: 0xFF, count: length)))
      }
    }
  }

  @Test
  func `an empty frame and an unknown code are parse failures`() {
    guard case .parseFailure = PacketParser.parse(Data()) else {
      Issue.record("Empty frame should be a parse failure")
      return
    }
    let unknown = (0...255).first { ResponseCode(rawValue: UInt8($0)) == nil }
    if let unknown {
      guard case .parseFailure = PacketParser.parse(Data([UInt8(unknown), 0x01])) else {
        Issue.record("Unknown code 0x\(String(unknown, radix: 16)) should be a parse failure")
        return
      }
    }
  }
}
