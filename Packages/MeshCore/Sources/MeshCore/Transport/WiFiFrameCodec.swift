import Foundation

/// Codec for WiFi/TCP frame encoding and decoding.
///
/// MeshCore WiFi protocol uses length-prefixed framing:
/// - Outbound (app to device): `<` (0x3C) + 2-byte length (LE) + payload
/// - Inbound (device to app): `>` (0x3E) + 2-byte length (LE) + payload
public enum WiFiFrameCodec: Sendable {
  /// Outbound frame delimiter (app to device)
  public static let outboundDelimiter: UInt8 = 0x3C // '<'

  /// Inbound frame delimiter (device to app)
  public static let inboundDelimiter: UInt8 = 0x3E // '>'

  /// Header size: delimiter (1) + length (2)
  public static let headerSize = 3

  /// Encodes a payload for transmission to the device.
  /// Format: `<` + 2-byte length (little-endian) + payload
  public static func encode(_ payload: Data) -> Data {
    var frame = Data(capacity: headerSize + payload.count)
    frame.append(outboundDelimiter)

    let length = UInt16(payload.count)
    frame.append(UInt8(length & 0xFF)) // low byte
    frame.append(UInt8((length >> 8) & 0xFF)) // high byte

    frame.append(payload)
    return frame
  }
}

/// Stateful decoder for incoming WiFi frames.
/// Buffers partial data and extracts complete frames.
public struct WiFiFrameDecoder: Sendable {
  private var buffer = Data()

  public init() {}

  /// Decodes incoming data, returning any complete frames.
  /// Partial frames are buffered for subsequent calls.
  public mutating func decode(_ data: Data) -> [Data] {
    buffer.append(data)
    var frames: [Data] = []
    var cursor = buffer.startIndex

    while let frame = extractFrame(from: &cursor) {
      frames.append(frame)
    }

    // Compact consumed bytes once per decode call. The previous
    // per-byte/per-frame `removeFirst` memmoved the remaining buffer on
    // every discarded byte and every extracted frame, which is O(n²)
    // under sustained inbound traffic.
    if cursor > buffer.startIndex {
      buffer.removeSubrange(buffer.startIndex..<cursor)
    }

    return frames
  }

  /// Extracts a single complete frame starting at `cursor`, advancing the
  /// cursor past any skipped garbage and the extracted frame.
  private func extractFrame(from cursor: inout Data.Index) -> Data? {
    // Skip any bytes until we find the delimiter
    while cursor < buffer.endIndex, buffer[cursor] != WiFiFrameCodec.inboundDelimiter {
      cursor += 1
    }

    // Need at least header
    let available = buffer.endIndex - cursor
    guard available >= WiFiFrameCodec.headerSize else {
      return nil
    }

    // Read length (little-endian) using indices relative to the cursor
    let length = Int(buffer[cursor + 1]) | (Int(buffer[cursor + 2]) << 8)
    let totalFrameSize = WiFiFrameCodec.headerSize + length

    // Wait for complete frame
    guard available >= totalFrameSize else {
      return nil
    }

    // Extract payload using proper range
    let payloadStart = cursor + WiFiFrameCodec.headerSize
    let payloadEnd = cursor + totalFrameSize
    let payload = Data(buffer[payloadStart..<payloadEnd])
    cursor = payloadEnd

    return payload
  }

  /// Clears the internal buffer.
  public mutating func reset() {
    buffer.removeAll()
  }
}
