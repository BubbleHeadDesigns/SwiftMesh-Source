//
//  SerialFrameCodecTests.swift
//  SwiftMeshTests
//

#if os(macOS)
import Testing
import Foundation
@testable import SwiftMesh

@Suite("SerialFrameCodec")
struct SerialFrameCodecTests {
    @Test("encode wraps a payload with marker and little-endian length")
    func encodeFramesPayload() {
        let payload = Data([0x01, 0x02, 0x03])
        let frame = SerialFrameCodec.encode(payload)
        #expect(frame == Data([UInt8(ascii: ">"), 0x03, 0x00, 0x01, 0x02, 0x03]))
    }

    @Test("decoder reassembles a single complete frame delivered in one chunk")
    func decodesSingleFrame() {
        var decoder = SerialFrameCodec.Decoder()
        let payload = Data([0xAA, 0xBB])
        let frame = Data([UInt8(ascii: "<"), 0x02, 0x00]) + payload
        let frames = decoder.feed(frame)
        #expect(frames == [payload])
    }

    @Test("decoder reassembles a frame split across multiple chunks")
    func decodesSplitFrame() {
        var decoder = SerialFrameCodec.Decoder()
        let payload = Data([0x10, 0x20, 0x30, 0x40])
        let frame = Data([UInt8(ascii: "<"), 0x04, 0x00]) + payload

        #expect(decoder.feed(frame.prefix(2)).isEmpty)
        let frames = decoder.feed(frame.suffix(from: 2))
        #expect(frames == [payload])
    }

    @Test("decoder skips noise before the frame marker")
    func skipsLeadingNoise() {
        var decoder = SerialFrameCodec.Decoder()
        let payload = Data([0x99])
        let frame = Data([0x00, 0x00]) + Data([UInt8(ascii: "<"), 0x01, 0x00]) + payload
        let frames = decoder.feed(frame)
        #expect(frames == [payload])
    }

    @Test("a stray marker with an impossible length doesn't swallow the real frame behind it")
    func strayMarkerIsSkipped() {
        var decoder = SerialFrameCodec.Decoder()
        let payload = Data([0x42, 0x43])
        // "<--" from boot text decodes to a length of 0x2D2D (11565).
        let stream = Data("<--".utf8) + Data([UInt8(ascii: "<"), 0x02, 0x00]) + payload
        #expect(decoder.feed(stream) == [payload])
    }

    @Test("a zero-length frame decodes to empty data")
    func zeroLengthFrame() {
        var decoder = SerialFrameCodec.Decoder()
        #expect(decoder.feed(Data([UInt8(ascii: "<"), 0x00, 0x00])) == [Data()])
    }
}
#endif
