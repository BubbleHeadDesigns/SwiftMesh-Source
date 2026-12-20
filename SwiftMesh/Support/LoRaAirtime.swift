import Foundation

/// Semtech SX1276/77/78/79 §4.1.1.7. Explicit header, payload CRC.
/// MeshCore reports the denominator of the coding rate, e.g. 5 for 4/5.
struct LoRaAirtime: Equatable {
    let symbolMilliseconds: Double
    let lowDataRateOptimization: Bool
    let payloadSymbols: Int
    let milliseconds: Double

    /// Deliberately uncapped so impossible packet counts remain visible.
    func hourlyShare(packets: Int) -> Double {
        milliseconds * Double(max(0, packets)) / 3_600_000
    }

    init?(bytes: Int, bandwidthKHz: Double, sf: Int, codingRate: Int, preamble: Int = 8) {
        guard (1...255).contains(bytes), (7...12).contains(sf), (5...8).contains(codingRate),
              (6...65535).contains(preamble), bandwidthKHz.isFinite,
              (7...500).contains(bandwidthKHz) else { return nil }
        symbolMilliseconds = Double(1 << sf) / bandwidthKHz
        lowDataRateOptimization = symbolMilliseconds > 16
        let blockBits = 4 * (sf - (lowDataRateOptimization ? 2 : 0))
        let payloadBits = max(0, 8 * bytes - 4 * sf + 28 + 16)
        let blocks = (payloadBits + blockBits - 1) / blockBits
        payloadSymbols = 8 + blocks * codingRate
        milliseconds = (Double(preamble + payloadSymbols) + 4.25) * symbolMilliseconds
    }
}

/// A lower bound using application bytes only. Each element is a separate
/// transmission, including the short final packet and its own preamble.
struct MediaAirtime {
    static let maxImageBytes = 60_000
    static let chunkBytes = 148
    let payloadSizes: [Int]
    var packets: Int { payloadSizes.count }

    private init(payloadSizes: [Int]) { self.payloadSizes = payloadSizes }

    static func photo(bytes: Int) -> Self? {
        guard (1...maxImageBytes).contains(bytes) else { return nil }
        let chunks = stride(from: 0, to: bytes, by: chunkBytes).map { 15 + min(chunkBytes, bytes - $0) }
        return Self(payloadSizes: [20] + chunks)
    }

    /// Reference budget only. VE3 mode 1 uses six bytes per 40 ms,
    /// 26 whole frames per packet and a six-byte voice header.
    static func voice1200(seconds: Int) -> Self? {
        guard (1...60).contains(seconds) else { return nil }
        let bytes = seconds * 150
        return Self(payloadSizes: stride(from: 0, to: bytes, by: 156).map { 6 + min(156, bytes - $0) })
    }

    func seconds(bandwidthKHz: Double, sf: Int, codingRate: Int, preamble: Int = 8) -> Double? {
        var total = 0.0
        for bytes in payloadSizes {
            guard let frame = LoRaAirtime(bytes: bytes, bandwidthKHz: bandwidthKHz, sf: sf,
                                          codingRate: codingRate, preamble: preamble) else { return nil }
            total += frame.milliseconds
        }
        return total / 1000
    }
}
