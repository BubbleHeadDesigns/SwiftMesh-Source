import Foundation

/// Represents a node discovery response.
/// Filter bitmask for node discovery requests.
///
/// Firmware treats the filter as a bitmask of advert node types and a node
/// only answers when its own type bit is set — `filter & (1 << advType)`.
/// A filter of `0` therefore matches *no* node type and guarantees an empty
/// scan; it does not mean "all types".
///
/// On current firmware only repeaters and sensors implement the discovery
/// handler; companions and room servers ignore requests regardless of the
/// filter.
public enum NodeDiscoveryFilter {
  /// Advert node-type bit positions (ADV_TYPE_CHAT=1 … ADV_TYPE_SENSOR=4).
  public static let chat: UInt8 = 1 << 1
  public static let repeater: UInt8 = 1 << 2
  public static let room: UInt8 = 1 << 3
  public static let sensor: UInt8 = 1 << 4
  /// Every defined node type — the correct "no filtering" value.
  public static let allNodeTypes: UInt8 = chat | repeater | room | sensor
}

public struct DiscoverResponse: Sendable, Equatable {
  /// The type of the discovered node.
  public let nodeType: UInt8
  /// The inbound signal-to-noise ratio.
  public let snrIn: Double
  /// The signal-to-noise ratio.
  public let snr: Double
  /// The received signal strength indicator in dBm.
  public let rssi: Int
  /// The path length to the discovered node.
  public let pathLength: UInt8
  /// The tag for request correlation.
  public let tag: Data
  /// The full public key of the discovered node.
  public let publicKey: Data

  /// Initializes a new discovery response object.
  public init(
    nodeType: UInt8,
    snrIn: Double,
    snr: Double,
    rssi: Int,
    pathLength: UInt8,
    tag: Data,
    publicKey: Data
  ) {
    self.nodeType = nodeType
    self.snrIn = snrIn
    self.snr = snr
    self.rssi = rssi
    self.pathLength = pathLength
    self.tag = tag
    self.publicKey = publicKey
  }
}

/// Represents an advertisement path response.
///
/// Contains the path data received in response to an advertisement path query.
public struct AdvertPathResponse: Sendable, Equatable {
  /// The timestamp when the advertisement was received.
  public let recvTimestamp: UInt32
  /// The length of the path in bytes.
  public let pathLength: UInt8
  /// The raw path data.
  public let path: Data

  /// Initializes a new advertisement path response.
  ///
  /// - Parameters:
  ///   - recvTimestamp: The receive timestamp.
  ///   - pathLength: The path length.
  ///   - path: The path data.
  public init(recvTimestamp: UInt32, pathLength: UInt8, path: Data) {
    self.recvTimestamp = recvTimestamp
    self.pathLength = pathLength
    self.path = path
  }
}
