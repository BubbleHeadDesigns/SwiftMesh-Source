import AVFoundation
import CVoice
import Foundation
import Observation

/// VE3 mode IDs are not the native Codec2 mode numbers.
struct PeerVoice: Equatable, Sendable {
    let mode: UInt8
    let seconds: Int
    let stride: Int
    let samples: Int
    let maxBytes: Int

    init?(mode: UInt8, seconds: Int, packets: Int) {
        guard mode <= 6, (1...30).contains(seconds), (1...75).contains(packets) else { return nil }
        self.mode = mode
        self.seconds = seconds
        stride = [4, 6, 6, 7, 7, 8, 8][Int(mode)]
        samples = mode == 2 || mode == 6 ? 160 : 320
        maxBytes = [160, 156, 156, 154, 154, 160, 160][Int(mode)]
    }

    func accepts(bytes: Int) -> Bool {
        (stride...maxBytes).contains(bytes) && bytes.isMultiple(of: stride)
    }

    /// SAR encodes each packet independently. Decode in order, without filling gaps.
    nonisolated func wave(_ packets: [Data]) -> Data? {
        guard (1...75).contains(packets.count) else { return nil }
        var pcm = Data()
        for packet in packets {
            guard !Task.isCancelled, accepts(bytes: packet.count) else { return nil }
            let count = packet.count / stride * samples
            guard pcm.count + count * 2 <= 30 * 16_000 else { return nil }
            var block = [Int16](repeating: 0, count: count)
            let written = packet.withUnsafeBytes { raw in
                sm_decode_voice(mode, raw.bindMemory(to: UInt8.self).baseAddress, packet.count, &block, count)
            }
            guard written == count else { return nil }
            block.withUnsafeBytes { pcm.append(contentsOf: $0) }
        }
        // Audio is signed little-endian 16-bit mono on supported Apple platforms.
        var result = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { result.append(contentsOf: $0) }
        }
        append(UInt32(36 + pcm.count))
        result.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(8000))
        append(UInt32(16000))
        append(UInt16(2))
        append(UInt16(16))
        result.append(Data("data".utf8))
        append(UInt32(pcm.count))
        result.append(pcm)
        return result
    }
}

@MainActor @Observable
final class PeerVoicePlayback {
    private var player: AVAudioPlayer?
    private var monitor: Task<Void, Never>?
    private(set) var playing = false
    private(set) var elapsed: TimeInterval = 0
    private(set) var failed = false
    var duration: TimeInterval { player?.duration ?? 0 }

    func load(_ wave: Data) -> Bool {
        clear()
        player = try? AVAudioPlayer(data: wave, fileTypeHint: AVFileType.wav.rawValue)
        return duration > 0
    }

    func toggle() {
        guard let player else { return }
        if playing {
            player.pause()
            elapsed = player.currentTime
            monitor?.cancel()
            playing = false
            return
        }
        failed = !player.play()
        guard !failed else { return }
        playing = true
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                if !player.isPlaying {
                    self.stop()
                    return
                }
                self.elapsed = player.currentTime
            }
        }
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        player?.stop()
        player?.currentTime = 0
        playing = false
        elapsed = 0
        failed = false
    }

    func clear() {
        stop()
        player = nil
    }
}

extension PeerVoice {
    func airtime(pieces: Int, bandwidth: Double, sf: Int, rate: Int) -> Double? {
        guard (1...75).contains(pieces),
              let frame = LoRaAirtime(bytes: 6 + maxBytes, bandwidthKHz: bandwidth, sf: sf, codingRate: rate)
        else { return nil }
        return frame.milliseconds * Double(pieces) / 1000
    }
}
