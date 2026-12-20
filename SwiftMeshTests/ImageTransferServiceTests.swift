//
//  ImageTransferServiceTests.swift
//  SwiftMeshTests
//
//  Exercises `ImageTransferService.handle(_:)`'s manifest/chunk reassembly
//  against hand-built datagrams matching the wire format documented in
//  ImageTransferService.swift (magic "SwM1", subtype 0 = manifest, subtype
//  1 = chunk). `send()` itself needs a live `MeshCoreSession` and isn't
//  covered here; this only verifies the receive-side state machine is
//  internally consistent.
//

import Testing
import Foundation
@testable import SwiftMesh
import MeshCore

@Suite("ImageTransferService")
@MainActor
struct ImageTransferServiceTests {
    private static let developerDataType: UInt16 = 0xFFFF
    private static let magic = Data("SwM1".utf8)

    private static func manifestDatagram(transferID: Data, totalSize: UInt32, chunkSize: UInt16, channel: UInt8 = 0) -> ChannelDatagram {
        var payload = magic
        payload.append(0) // subtype: manifest
        payload.append(transferID)
        payload.appendLittleEndian(totalSize)
        payload.append(UInt8(chunkSize & 0xFF))
        payload.append(UInt8((chunkSize >> 8) & 0xFF))
        payload.append(0x00) // mime: jpeg
        return ChannelDatagram(channelIndex: channel, pathLength: 0xFF, dataType: Self.developerDataType, data: payload, snr: 8.0)
    }

    private static func chunkDatagram(transferID: Data, index: UInt16, payload: Data, channel: UInt8 = 0) -> ChannelDatagram {
        var data = magic
        data.append(1) // subtype: chunk
        data.append(transferID)
        data.append(UInt8(index & 0xFF))
        data.append(UInt8((index >> 8) & 0xFF))
        data.append(payload)
        return ChannelDatagram(channelIndex: channel, pathLength: 0xFF, dataType: Self.developerDataType, data: data, snr: 8.0)
    }

    @Test("a manifest followed by its chunks reassembles the original bytes")
    func reassemblesCompleteTransfer() {
        let service = ImageTransferService()
        let transferID = Data([1, 2, 3, 4, 5, 6, 7, 8])
        let original = Data((0..<25).map { UInt8($0) })
        let chunkSize: UInt16 = 10

        #expect(service.handle(Self.manifestDatagram(transferID: transferID, totalSize: UInt32(original.count), chunkSize: chunkSize)) == nil)

        var result: (transferID: Data, imageData: Data)?
        var offset = 0
        var index: UInt16 = 0
        while offset < original.count {
            let end = min(offset + Int(chunkSize), original.count)
            let outcome = service.handle(Self.chunkDatagram(transferID: transferID, index: index, payload: original[offset..<end]))
            if outcome != nil { result = outcome }
            offset = end
            index += 1
        }

        #expect(result?.transferID == transferID)
        #expect(result?.imageData == original)
    }

    @Test("chunks delivered out of order still reassemble correctly")
    func reassemblesOutOfOrderChunks() {
        let service = ImageTransferService()
        let transferID = Data([9, 9, 9, 9, 9, 9, 9, 9])
        let original = Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
        let chunkSize: UInt16 = 2

        _ = service.handle(Self.manifestDatagram(transferID: transferID, totalSize: UInt32(original.count), chunkSize: chunkSize))

        // Deliver chunk 2, then 0, then 1 — reassembly should not depend on order.
        #expect(service.handle(Self.chunkDatagram(transferID: transferID, index: 2, payload: original[4..<6])) == nil)
        #expect(service.handle(Self.chunkDatagram(transferID: transferID, index: 0, payload: original[0..<2])) == nil)
        let result = service.handle(Self.chunkDatagram(transferID: transferID, index: 1, payload: original[2..<4]))

        #expect(result?.imageData == original)
    }

    @Test("a chunk for an unknown transfer id is ignored")
    func ignoresChunkWithoutManifest() {
        let service = ImageTransferService()
        let result = service.handle(Self.chunkDatagram(transferID: Data(repeating: 0, count: 8), index: 0, payload: Data([1, 2, 3])))
        #expect(result == nil)
    }

    @Test("a datagram with the wrong dataType is ignored")
    func ignoresWrongDataType() {
        let service = ImageTransferService()
        let datagram = ChannelDatagram(channelIndex: 0, pathLength: 0xFF, dataType: 0x1234, data: Data([1, 2, 3, 4, 5, 6]), snr: 5)
        #expect(service.handle(datagram) == nil)
    }

    @Test("a datagram missing the magic bytes is ignored")
    func ignoresMissingMagic() {
        let service = ImageTransferService()
        let datagram = ChannelDatagram(channelIndex: 0, pathLength: 0xFF, dataType: Self.developerDataType, data: Data([0, 1, 2, 3, 4, 5, 6]), snr: 5)
        #expect(service.handle(datagram) == nil)
    }

    @Test("two concurrent transfers on different channels don't collide")
    func distinguishesChannels() {
        let service = ImageTransferService()
        let transferID = Data([1, 1, 1, 1, 1, 1, 1, 1]) // same id, different channel
        let dataA = Data([1, 2, 3, 4])
        let dataB = Data([9, 8, 7, 6])

        _ = service.handle(Self.manifestDatagram(transferID: transferID, totalSize: 4, chunkSize: 4, channel: 0))
        _ = service.handle(Self.manifestDatagram(transferID: transferID, totalSize: 4, chunkSize: 4, channel: 1))

        let resultA = service.handle(Self.chunkDatagram(transferID: transferID, index: 0, payload: dataA, channel: 0))
        let resultB = service.handle(Self.chunkDatagram(transferID: transferID, index: 0, payload: dataB, channel: 1))

        #expect(resultA?.imageData == dataA)
        #expect(resultB?.imageData == dataB)
    }
}
