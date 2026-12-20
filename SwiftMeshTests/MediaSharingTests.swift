import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers
import MeshCore
import SwiftData
import Testing
@testable import SwiftMesh

@MainActor
struct MediaSharingTests {
    let sender = Data(repeating: 1, count: 32)
    let receiver = Data(repeating: 2, count: 32)

    @Test(arguments: UInt8(0)...6)
    func codec(mode: UInt8) throws {
        let clip = try #require(OutgoingVoice(samples: [Int16](repeating: 0, count: 8001), mode: mode, id: 10))
        #expect(clip.spec.seconds == 2)
        #expect(clip.packets.allSatisfy { clip.spec.accepts(bytes: $0.count) })
        let wave = try #require(clip.spec.wave(clip.packets))
        let samples = (wave.count - 44) / 2
        #expect((8001..<(8001 + clip.spec.samples)).contains(samples))
        #expect(clip.announcement.hasPrefix("VE3:a:"))
        #expect(clip.sessionBytes == Data([0,0,0,10]))
    }

    @Test func captureBoundaries() throws {
        #expect(OutgoingVoice(samples: [], mode: 1) == nil)
        #expect(OutgoingVoice(samples: [1], mode: 7) == nil)
        #expect(OutgoingVoice(samples: Array(repeating: 0, count: 240001), mode: 1) == nil)
        #expect(VoiceSamples(rate: 0) == nil)
        let full = try #require(OutgoingVoice(samples: Array(repeating: 0, count: 240000), mode: 6))
        #expect(full.packets.count == 75)
        let storage = try #require(VoiceSamples(rate: 48000))
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
        buffer.frameLength = 48000
        let channel = try #require(buffer.floatChannelData?[0])
        for i in 0..<48000 { channel[i] = 0.3 * sin(Float(i) * 0.05) }
        storage.append(buffer)
        let converted = try #require(storage.converted())
        #expect(converted.count == 8000)
        #expect(converted.contains { $0 != 0 })
        for _ in 0..<31 { storage.append(buffer) }
        #expect(storage.seconds == 30)
        #expect(storage.converted()?.count == 240000)
    }

    @Test func requestValidation() throws {
        let clip = try #require(OutgoingVoice(samples: Array(repeating: 10, count: 5000), mode: 6, id: 10))
        let all = Data([114,0,0,0,10,0,2,2,2,2,2,2,0])
        #expect(clip.requested(all, peer: receiver) == [0,1])
        #expect(clip.requested(all, peer: sender) == nil)
        for offset in [0,1,4,5,7,12] {
            var bad = all
            bad[offset] = 255
            #expect(clip.requested(bad, peer: receiver) == nil)
        }
        var missing = Data(all.prefix(12))
        missing[5] = 1
        for tail in [[0],[1,2],[1,0,1],[2,1,1]] as [[UInt8]] {
            #expect(clip.requested(missing + Data(tail), peer: receiver) == nil)
        }
        #expect(clip.requested(missing + Data([1,1]), peer: receiver) == [1])
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    private func inputPhoto(noise: Bool = false) throws -> Data {
        let width = noise ? 800 : 8
        let height = noise ? 600 : 6
        let canvas = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        if noise {
            var seed: UInt32 = 42
            let raw = try #require(canvas.data)
            for i in 0..<(height * canvas.bytesPerRow) {
                seed = seed &* 1664525 &+ 1013904223
                raw.storeBytes(of: UInt8(seed >> 24), toByteOffset: i, as: UInt8.self)
            }
        }
        let pixels = try #require(canvas.makeImage())
        let data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 1.25, kCGImagePropertyGPSLatitudeRef: "N"]]
        CGImageDestinationAddImage(target, pixels, metadata as CFDictionary)
        try #require(CGImageDestinationFinalize(target))
        return data as Data
    }

    @Test func cancelledPhotoPreparation() async throws {
        let input = try inputPhoto()
        let job = Task { @MainActor in OutgoingPhoto(input: input) }
        job.cancel()
        let result = await job.value
        #expect(result == nil)
    }

    @Test func directPhotoPreparation() throws {
        let input = try inputPhoto(noise: true)
        func properties(_ data: Data) throws -> [CFString: Any] {
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        }
        let original = try properties(input)
        #expect(original[kCGImagePropertyGPSDictionary] != nil)
        let photo = try #require(OutgoingPhoto(input: input, id: 10))
        let output = photo.packets.reduce(Data(), +)
        let prepared = try properties(output)
        #expect(prepared[kCGImagePropertyGPSDictionary] == nil)
        #expect(photo.width < photo.height)
        #expect(photo.preview?.width == photo.width)
        #expect(photo.packets.count <= 128 && output.count <= 19_456)
        #expect(photo.packets.dropLast().allSatisfy { $0.count == 152 })
        #expect(photo.announcement.hasPrefix("IE4:a:1:"))
        #expect(photo.frame(0).starts(with: [0x49,0,0,0,10,0]))
        #expect(OutgoingPhoto(input: Data([1,2,3])) == nil)
        let all = Data([0x69,0,0,0,10,0,2,2,2,2,2,2,0])
        #expect(photo.requested(all, peer: receiver) == Array(photo.packets.indices))
        var wrong = all
        wrong[0] = 0x72
        #expect(photo.requested(wrong, peer: receiver) == nil)
        var missing = Data(all.prefix(12))
        missing[5] = 1
        #expect(photo.requested(missing + Data([2,0,0]), peer: receiver) == nil)
        #expect(photo.requested(missing + Data([1,UInt8(photo.packets.count)]), peer: receiver) == nil)
    }

    @Test(arguments: [false, true]) func twoPeerTransfer(photo: Bool) async throws {
        let store = try ModelContainer(for: PersistedMessage.self, MessageReaction.self, PersistedContact.self,
            PersistedChannel.self, ScheduledMessage.self, PersistedRxLogEntry.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = store.mainContext
        func contact(_ key: Data, _ profile: String) -> PersistedContact {
            let row = PersistedContact(id: key.hexString, deviceProfileID: profile, publicKeyHex: key.hexString,
                typeRawValue: 1, flagsRawValue: 0, advertisedName: "Lab", lastAdvertisement: .now,
                lastModified: .now, latitude: 0, longitude: 0, outPathLength: 0, outPathHex: "")
            context.insert(row)
            return row
        }
        let peer = contact(receiver, "one")
        _ = contact(sender, "two")
        try context.save()
        let source = MockTransport()
        let sink = MockTransport()
        let one = MeshCoreSession(transport: source)
        let two = MeshCoreSession(transport: sink)
        let center = MessagingCenter(modelContext: context)
        let sharing = center.peerMedia.sharing
        let download = PeerMediaDownload(idle: .seconds(2))
        let clip: any OutgoingMedia
        if photo {
            let input = try inputPhoto()
            clip = try #require(OutgoingPhoto(input: input, id: 10))
        } else {
            clip = try #require(OutgoingVoice(samples: Array(repeating: 300, count: 4800), mode: 6, id: 10))
        }
        let expectedFrames = clip.packets.indices.map { clip.frame($0) }
        let target = MediaTarget(profile: "one", identity: sender, peer: receiver)
        var frames: [Data] = []
        var requests: [Data] = []
        var announcements: [String] = []
        var path: UInt8 = 0
        let driver = Task { @MainActor in
            var counts = [0,0]
            while !Task.isCancelled {
                for (index, transport) in [source, sink].enumerated() {
                    for packet in await transport.sentData.dropFirst(counts[index]) {
                        counts[index] += 1
                        switch packet.first {
                        case CommandCode.appStart.rawValue:
                            var info = SessionReadinessTests.makeSelfInfoPacket()
                            info[56] = 7 // SF7 limits the test pacing delay.
                            if index == 1 { info.replaceSubrange(4..<36, with: receiver) }
                            await transport.simulateReceive(info)
                        case CommandCode.getMessage.rawValue:
                            await transport.simulateReceive(Data([ResponseCode.noMoreMessages.rawValue]))
                        case CommandCode.getContactByKey.rawValue:
                            var reply = Data([ResponseCode.contact.rawValue]) + (index == 0 ? receiver : sender)
                            reply.append(contentsOf: [1,0,path])
                            reply.append(Data(repeating: 0, count: 112))
                            await transport.simulateReceive(reply)
                        case CommandCode.sendMessage.rawValue:
                            #expect(packet[7..<13].elementsEqual(receiver.prefix(6)))
                            announcements.append(String(decoding: packet.dropFirst(13), as: UTF8.self))
                            await source.simulateReceive(Data([6,0,1,2,3,4,100,0,0,0]))
                            await source.simulateReceive(Data([0x82,1,2,3,4,10,0,0,0]))
                        case CommandCode.sendRawData.rawValue:
                            #expect(packet[1] == 0)
                            let payload = Data(packet.dropFirst(2))
                            let push = Data([0x84,0,0,255]) + payload
                            await transport.simulateOK()
                            if index == 0 {
                                frames.append(payload)
                                if frames.count != 2 { await sink.simulateReceive(push) }
                            } else {
                                requests.append(payload)
                                await source.simulateReceive(push)
                            }
                        default: break
                        }
                    }
                }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { driver.cancel(); center.detach(); download.reset() }
        try await one.start()
        try await two.start()
        center.attach(session: one, deviceProfileID: "one", selfName: "Sender")
        download.attach(two, profile: "two", context: context)
        let staleSession = await center.announceMedia(clip, contact: peer, target: target, expectedSession: two)
        #expect(!staleSession && announcements.isEmpty)
        path = 1
        let rejected = await center.announceMedia(clip, contact: peer, target: target, expectedSession: one)
        #expect(!rejected && announcements.isEmpty)
        path = 0
        let started = await center.announceMedia(clip, contact: peer, target: target, expectedSession: one)
        try #require(started)
        try await waitFor { !announcements.isEmpty }
        #expect(announcements == [photo ? clip.announcement : "VE3:a:6:2:1"])
        #expect(sharing.expiresAt != nil)
        let competing = await center.announceMedia(clip, contact: peer, target: target, expectedSession: one)
        #expect(!competing)
        #expect(frames.isEmpty)
        let row = PersistedMessage(deviceProfileID: "two", kind: .direct, peerPublicKeyHex: sender.hexString,
            text: announcements[0], senderTimestamp: .now, isOutgoing: false)
        context.insert(row)
        try context.save()
        let offer = try #require(PeerMediaOffer(row))
        download.start(offer, reviewed: download.requestedIndices(for: offer))
        try await waitFor { sharing.pending != nil }
        #expect(frames.isEmpty)
        let first = try #require(sharing.pending)
        sharing.approve(first)
        sharing.approve(first)
        try await waitFor { download.phase == .paused }
        #expect(frames == expectedFrames)
        download.start(offer, reviewed: download.requestedIndices(for: offer))
        try await waitFor { sharing.pending != nil }
        let retry = try #require(sharing.pending)
        #expect(retry.indices == [1])
        sharing.approve(retry)
        try await waitFor { download.phase == .ready }
        #expect(frames == expectedFrames + [clip.frame(1)])
        #expect(download.parts?.complete == clip.packets.reduce(Data(), +))
        #expect(!download.playback.playing)
        #expect(requests.count == 2)
        #expect(download.expiresAt != nil)
        if photo {
            #expect(download.preview?.width == 6)
            #expect(download.preview?.height == 8)
            #expect(requests[1] == Data([0x69,0,0,0,10,1,2,2,2,2,2,2,1,1]))
        }
        download.cancel()
        download.start(offer, reviewed: retry.indices.map { UInt8($0) })
        #expect(download.phase == .idle)
        #expect(download.parts == nil)
        let replay = Data([0x84,0,0,255]) + requests[0]
        await source.simulateReceive(replay)
        try await waitFor { sharing.pending != nil }
        let stale = try #require(sharing.pending)
        sharing.decline()
        sharing.approve(stale)
        #expect(!sharing.sending)
        await source.simulateReceive(replay)
        try await waitFor { sharing.pending != nil }
        let blocked = try #require(sharing.pending)
        peer.isBlocked = true
        sharing.approve(blocked)
        try await waitFor { sharing.failed }
        #expect(frames.count == expectedFrames.count + 1)

        // A new approval can be revoked between the first and second raw writes.
        peer.isBlocked = false
        await source.simulateReceive(replay)
        try await waitFor { sharing.pending != nil }
        let interrupted = try #require(sharing.pending)
        sharing.approve(interrupted)
        try await waitFor { frames.count == expectedFrames.count + 2 }
        let activeID = try #require(sharing.messageID)
        sharing.stopSharing(messageID: UUID())
        #expect(sharing.messageID == activeID)
        sharing.stopSharing(messageID: activeID)
        try await Task.sleep(for: .seconds(2))
        #expect(frames.count == expectedFrames.count + 2)
        #expect(sharing.messageID == nil && !sharing.sending)

        let rows = try context.fetch(FetchDescriptor<PersistedMessage>())
        let outgoing = try #require(rows.first { $0.isOutgoing })
        let stream = await one.events(filter: .eventType { if case .rawData = $0 { true } else { false } })
        sharing.cache(clip, message: outgoing, target: target, session: one,
                      context: context, stream: stream, lifetime: .milliseconds(300))
        await source.simulateReceive(replay)
        try await waitFor { sharing.pending != nil }
        let expired = try #require(sharing.pending)
        try await waitFor { sharing.messageID == nil }
        sharing.approve(expired)
        #expect(!sharing.sending && frames.count == expectedFrames.count + 2)
        #expect(sharing.expiresAt == nil)
        #expect(announcements.count == 1)
        center.detach()
        #expect(sharing.messageID == nil && sharing.pending == nil)
        await one.stop()
        await two.stop()
    }
}
