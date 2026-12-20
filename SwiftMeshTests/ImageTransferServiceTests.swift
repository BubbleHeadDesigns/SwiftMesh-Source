//
//  ImageTransferServiceTests.swift
//  SwiftMeshTests
//
//  Exercises `ImageTransferService.handle(_:)`'s manifest/chunk reassembly
//  against hand-built datagrams matching the wire format documented in
//  ImageTransferService.swift (magic "SwM1", subtype 0 = manifest, subtype
//  1 = chunk). A synthetic writer exercises transmission without RF.
//

import Testing
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import SwiftData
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

extension ImageTransferServiceTests {
    @Test("Repeating the manifest preserves received chunks")
    func repeatedManifest() {
        let service = ImageTransferService()
        let id = Data(repeating: 7, count: 8)
        let start = Self.manifestDatagram(transferID: id, totalSize: 3, chunkSize: 2)
        _ = service.handle(start)
        _ = service.handle(Self.chunkDatagram(transferID: id, index: 0, payload: Data([1, 2])))
        _ = service.handle(start)
        let complete = service.handle(Self.chunkDatagram(transferID: id, index: 1, payload: Data([3])))
        #expect(complete?.imageData == Data([1, 2, 3]))
    }

    @Test("A short middle chunk must not produce a truncated photo")
    func malformedLength() {
        let service = ImageTransferService()
        let id = Data(repeating: 8, count: 8)
        _ = service.handle(Self.manifestDatagram(transferID: id, totalSize: 4, chunkSize: 2))
        _ = service.handle(Self.chunkDatagram(transferID: id, index: 0, payload: Data([1])))
        let result = service.handle(Self.chunkDatagram(transferID: id, index: 1, payload: Data([3, 4])))
        #expect(result == nil)
        #expect(service.handle(Self.chunkDatagram(transferID: id, index: 0, payload: Data([1, 2])))?.imageData == Data([1, 2, 3, 4]))
    }
}

extension ImageTransferServiceTests {
    private func frame(_ payload: Data, channel: UInt8 = 0) -> ChannelDatagram {
        ChannelDatagram(channelIndex: channel, pathLength: 0xff, dataType: 0xffff, data: payload, snr: 5)
    }

    @Test("Maximum transfer remains alive beyond two minutes of continuous progress")
    func maximumTransfer() async throws {
        let service = ImageTransferService()
        let source = Data((0..<60_000).map { UInt8(truncatingIfNeeded: $0) })
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var packets: [Data] = []
        try await ImageTransferService.transmit(source, delay: .zero) { type, payload in
            #expect(type == 0xffff)
            packets.append(payload)
        }
        #expect(packets.count == 407)
        #expect(packets.map(\.count) == MediaAirtime.photo(bytes: source.count)?.payloadSizes)
        #expect(packets.first?.prefix(5) == Data([83, 119, 77, 49, 0]))
        var results: [Data] = []
        for (index, payload) in packets.enumerated() {
            if let image = service.handle(frame(payload), now: start.addingTimeInterval(Double(index) * 0.3)) {
                results.append(image.imageData)
            }
        }
        #expect(results == [source])
        for packet in packets {
            if service.handle(frame(packet), now: start.addingTimeInterval(130)) != nil {
                Issue.record("A duplicate transfer was delivered")
            }
        }
    }

    @Test("Only valid new chunks extend the idle window and session reset discards partial data")
    func idleExpiry() {
        let service = ImageTransferService()
        let id = Data(repeating: 2, count: 8)
        let start = Self.manifestDatagram(transferID: id, totalSize: 3, chunkSize: 2)
        let first = Self.chunkDatagram(transferID: id, index: 0, payload: Data([1, 2]))
        let last = Self.chunkDatagram(transferID: id, index: 1, payload: Data([3]))
        let now = Date.now
        _ = service.handle(start, now: now)
        _ = service.handle(first, now: now)
        _ = service.handle(first, now: now.addingTimeInterval(119))
        _ = service.handle(start, now: now.addingTimeInterval(119))
        #expect(service.handle(last, now: now.addingTimeInterval(120)) == nil)
        _ = service.handle(start)
        _ = service.handle(first)
        service.reset()
        #expect(service.handle(last) == nil)
    }

    @Test("Unsupported media, oversize frames, conflicting chunks and impossible indices are ignored")
    func invalidPackets() {
        let service = ImageTransferService()
        let id = Data(repeating: 3, count: 8)
        let manifest = Self.manifestDatagram(transferID: id, totalSize: 3, chunkSize: 2)
        let first = Self.chunkDatagram(transferID: id, index: 0, payload: Data([1, 2]))
        let last = Self.chunkDatagram(transferID: id, index: 1, payload: Data([3]))
        var unsupported = manifest.data
        unsupported[19] = 1
        for bad in [frame(unsupported), frame(manifest.data + Data([0])),
                    Self.manifestDatagram(transferID: id, totalSize: 3, chunkSize: 149)] {
            _ = service.handle(bad)
            _ = service.handle(first)
            #expect(service.handle(last) == nil)
        }
        _ = service.handle(frame((Data([0]) + manifest.data).dropFirst()))
        _ = service.handle(first)
        _ = service.handle(Self.chunkDatagram(transferID: id, index: 0, payload: Data([9, 9])))
        _ = service.handle(Self.chunkDatagram(transferID: id, index: .max, payload: Data([9])))
        #expect(service.handle(frame(last.data + Data([4]))) == nil)
        #expect(service.handle(last)?.imageData == Data([1, 2, 3]))
    }

    @Test("Writer failure stops further submissions and cancellation never sends a manifest")
    func interruptedWriter() async throws {
        let bytes = Data(repeating: 1, count: 600)
        var writes = 0
        do {
            try await ImageTransferService.transmit(bytes, delay: .zero) { _, _ in
                writes += 1
                if writes == 2 { throw CancellationError() }
            }
            Issue.record("Expected interrupted transfer")
        } catch is CancellationError {}
        #expect(writes == 2)
        let task = Task { @MainActor in
            try await ImageTransferService.transmit(bytes, delay: .zero) { _, _ in
                Issue.record("Cancelled write")
            }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

extension ImageTransferServiceTests {
    private func testJPEG() throws -> Data {
        let bitmap = try #require(CGContext(data: nil, width: 40, height: 36, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        bitmap.setFillColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 40, height: 36))
        let pixels = try #require(bitmap.makeImage())
        let bytes = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, pixels, nil)
        try #require(CGImageDestinationFinalize(target))
        #expect(!ImageTransferService.validJPEG(bytes as Data))
        return try #require(ImageTransferService.prepareJPEG(from: bytes as Data))
    }

    @Test("Generated JPEGs survive framing and resending without recompression")
    func jpegRetry() async throws {
        let jpeg = try testJPEG()
        #expect(ImageTransferService.validJPEG(jpeg))
        #expect(!ImageTransferService.validJPEG(Data(jpeg.dropLast())))
        #expect(ImageTransferService.prepareJPEG(from: Data([0, 1, 2])) == nil)
        let service = ImageTransferService()
        var received: Data?
        try await ImageTransferService.transmit(jpeg, delay: .zero) { _, packet in
            if let complete = service.handle(frame(packet)) { received = complete.imageData }
        }
        #expect(received == jpeg)
        let store = try ModelContainer(for: PersistedMessage.self, MessageReaction.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let row = PersistedMessage(deviceProfileID: "p", kind: .channel, channelIndex: 1, text: "",
                                   senderTimestamp: .now, isOutgoing: true, deliveryStatus: .failed, imageData: jpeg)
        let context = store.mainContext
        context.insert(row)
        try context.save()
        var handedOff: Data?
        let outcome = MessagingCenter.attemptRetry(row, in: context, profile: "p", senderName: "Test",
            contactsLookup: { _ in nil }, enqueue: { target in
                if case let .image(bytes, 1) = target { handedOff = bytes }
                return nil
            })
        #expect(outcome == .rejected)
        #expect(handedOff == jpeg && row.imageData == jpeg && !row.isDeleted)
    }

    @Test("Changed channel rejects a photo and detach preserves an interrupted JPEG for manual retry")
    func changedChannel() async throws {
        let store = try ModelContainer(for: PersistedMessage.self, MessageReaction.self, ScheduledMessage.self,
            PersistedChannel.self, PersistedRxLogEntry.self, PersistedContact.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = store.mainContext
        let channel = PersistedChannel(deviceProfileID: "p", index: 1, name: "Lab",
                                       secretHex: String(repeating: "ab", count: 16))
        context.insert(channel)
        try context.save()
        let expected = try #require(ChannelDestination.current(in: context, profile: "p", index: 1))
        let transport = MockTransport()
        let session = MeshCoreSession(transport: transport)
        let center = MessagingCenter(modelContext: context)
        center.attach(session: session, deviceProfileID: "p", selfName: "Lab")
        let jpeg = try testJPEG()
        channel.secretHex = String(repeating: "cd", count: 16)
        try context.save()
        #expect(center.sendImage(jpeg, toChannel: 1, expected: expected) == nil)
        let fresh = try #require(ChannelDestination.current(in: context, profile: "p", index: 1))
        let row = try #require(center.sendImage(jpeg, toChannel: 1, expected: fresh))
        center.detach()
        await Task.yield()
        #expect(await transport.sentData.isEmpty)
        #expect(row.deliveryStatus == .failed)
        let saved = try ModelContext(store).fetch(FetchDescriptor<PersistedMessage>())
        #expect(saved.count == 1)
        #expect(saved.first?.imageData == jpeg && saved.first?.channelFingerprint == fresh)
    }
}

extension ImageTransferServiceTests {
    @Test("MeshCore SAR IE4 and VE3 reference fields are display-only")
    func peerAnnouncements() {
        // Reference fields and source revision in docs/INTEROPERABILITY.md.
        let image = "IE4:a:0:e:74:4r:1mc"
        let voice = "VE3:a:1:4:3"
        #expect(PeerMediaAnnouncement.parse(image, channelSender: false) ==
                .image(format: "AVIF", width: 256, height: 171, bytes: 2100))
        #expect(PeerMediaAnnouncement.parse("Lab: " + voice, channelSender: true) == .voice(seconds: 3))
        #expect(PeerMediaAnnouncement.parse("Lab: " + voice, channelSender: false) == nil)
        for invalid in ["VE3:bad_sid:1:2:1000", "IE1:a:0:e:74:4r:1mc", "VE3:a:1:0:3", "VE3:a:7:4:3",
                        "VE3:a:1:4:gp", "VE3:a:1:4:-1", "IE4:a:2:e:74:4r:1mc", "IE4:a:0:e:0:4r:1mc",
                        "IE4:a:0:e:74:4r:", "VE3:zzzzzzzz:1:4:3", voice + ":extra", "see " + image] {
            #expect(PeerMediaAnnouncement.parse(invalid, channelSender: false) == nil)
        }
    }
}
