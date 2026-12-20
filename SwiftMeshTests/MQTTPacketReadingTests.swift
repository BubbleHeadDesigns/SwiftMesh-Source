//
//  MQTTPacketReadingTests.swift
//  SwiftMeshTests
//
//  Receive-side limits for MQTTClient: a broker controls the length field,
//  so an oversized or malformed one must be refused before the client
//  tries to read (and allocate) the claimed payload.
//

import Testing
import Foundation
@testable import SwiftMesh

/// Serves bytes from a buffer and records the largest single read asked of
/// it, so a test can prove an oversized payload was never requested.
private final class ByteSource: @unchecked Sendable {
    private var bytes: [UInt8]
    private(set) var largestRead = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    func read(_ count: Int) throws -> Data {
        largestRead = max(largestRead, count)
        guard bytes.count >= count else { throw MQTTClient.ClientError.connectionFailed("connection closed") }
        let chunk = Data(bytes.prefix(count))
        bytes.removeFirst(count)
        return chunk
    }
}

@Suite("MQTT packet reading")
struct MQTTPacketReadingTests {
    @Test("a CONNACK is read whole")
    func readsConnack() async throws {
        let source = ByteSource([0x20, 0x02, 0x00, 0x00])
        let packet = try await MQTTClient.readPacket { try source.read($0) }
        #expect(packet == Data([0x20, 0x02, 0x00, 0x00]))
    }

    @Test("a packet at the size cap is accepted")
    func acceptsPacketAtCap() async throws {
        let length = MQTTClient.maxIncomingPacketBytes
        let source = ByteSource([0x30] + [UInt8](MQTTClient.encodeRemainingLength(length)) + [UInt8](repeating: 0x41, count: length))
        let packet = try await MQTTClient.readPacket { try source.read($0) }
        #expect(packet.count == 1 + MQTTClient.encodeRemainingLength(length).count + length)
    }

    @Test("a packet over the cap is refused without reading its payload")
    func refusesOversizedPacket() async {
        let claimed = MQTTClient.maxIncomingPacketBytes + 1
        let source = ByteSource([0x30] + [UInt8](MQTTClient.encodeRemainingLength(claimed)))
        await #expect(throws: (any Error).self) {
            try await MQTTClient.readPacket { try source.read($0) }
        }
        #expect(source.largestRead == 1)
    }

    @Test("a maximal four-byte length (about 256 MB) is refused without reading")
    func refusesHugeClaimedLength() async {
        let source = ByteSource([0x30, 0xFF, 0xFF, 0xFF, 0x7F])
        await #expect(throws: (any Error).self) {
            try await MQTTClient.readPacket { try source.read($0) }
        }
        #expect(source.largestRead == 1)
    }

    @Test("a fifth length byte is malformed")
    func refusesFiveLengthBytes() async {
        let source = ByteSource([0x30, 0x80, 0x80, 0x80, 0x80, 0x01])
        await #expect(throws: (any Error).self) {
            try await MQTTClient.readPacket { try source.read($0) }
        }
    }

    @Test("a stream that ends mid-payload fails instead of returning a short packet")
    func truncatedPayloadFails() async {
        let source = ByteSource([0x30, 0x05, 0x41, 0x42])
        await #expect(throws: (any Error).self) {
            try await MQTTClient.readPacket { try source.read($0) }
        }
    }
}
