import Foundation
import Testing
@testable import SwiftMesh

@MainActor
struct PeerVoiceTests {
    @Test(arguments: UInt8(0)...6)
    func decodeModes(mode: UInt8) throws {
        let spec = try #require(PeerVoice(mode: mode, seconds: 2, packets: 1))
        let bytes = [160,156,156,154,154,160,160][Int(mode)]
        let expectedSamples = [12800,8320,4160,7040,7040,6400,3200][Int(mode)]
        let packet = Data(repeating: 0x55, count: bytes)
        let wave = try #require(spec.wave([packet]))
        #expect(wave.count == 44 + expectedSamples * 2)
        #expect(wave.starts(with: Data("RIFF".utf8)))
        #expect(wave.dropFirst(44).contains { $0 != 0 })
        let player = PeerVoicePlayback()
        #expect(player.load(wave))
        #expect(abs(player.duration - Double(expectedSamples) / 8000) < 0.001)
        #expect(!player.playing)
        player.clear()
        #expect(player.duration == 0)
        #expect(spec.wave([packet.dropLast()]) == nil)
        #expect(spec.wave([packet + Data(repeating: 1, count: spec.stride)]) == nil)
        #expect(spec.wave([]) == nil)
    }

    @Test func voiceBoundsAndAirtime() throws {
        #expect(PeerVoice(mode: 7, seconds: 1, packets: 1) == nil)
        let voice = try #require(PeerVoice(mode: 1, seconds: 3, packets: 4))
        let fast = try #require(voice.airtime(pieces: 4, bandwidth: 125, sf: 7, rate: 5))
        let slow = try #require(voice.airtime(pieces: 4, bandwidth: 125, sf: 12, rate: 5))
        #expect(fast > 0 && slow > fast)
        #expect(voice.airtime(pieces: 1, bandwidth: 125, sf: 7, rate: 5) == fast / 4)
        #expect(voice.airtime(pieces: 0, bandwidth: 125, sf: 7, rate: 5) == nil)
        #expect(voice.wave(Array(repeating: Data(repeating: 0, count: 156), count: 29)) == nil)
    }

    @Test func voiceIsolation() throws {
        let row = PersistedMessage(deviceProfileID: "lab", kind: .direct,
            peerPublicKeyHex: String(repeating: "02", count: 32), text: "VE3:a:1:4:3",
            senderTimestamp: .now, isOutgoing: false)
        let offer = try #require(PeerMediaOffer(row))
        var state = PeerMediaParts(offer: offer)
        for bad in [[73,0,0,0,10,1], [86,0,0,0,11,1], [86,0,0,0,10,4]] as [[UInt8]] {
            let accepted = state.accept(Data(bad) + Data(repeating: 0, count: 6))
            #expect(!accepted)
        }
        let header = Data([86,0,0,0,10,1])
        let truncated = state.accept(header + Data(repeating: 0, count: 5))
        let valid = state.accept(header + Data(repeating: 1, count: 6))
        let duplicate = state.accept(header + Data(repeating: 2, count: 6))
        #expect(!truncated && valid && !duplicate)
        #expect(state.missing == [0,2,3])
    }
}
