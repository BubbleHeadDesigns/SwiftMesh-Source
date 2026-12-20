import Foundation
import Testing
import MeshCore
import ImageIO
import SwiftData
import UniformTypeIdentifiers
@testable import SwiftMesh

@MainActor
struct PeerMediaDownloadTests {
    private let peer = Data(repeating: 2, count: 32)
    private let local = Data(repeating: 1, count: 32)

    private func message(_ text: String = "IE4:a:1:3:4:4:6") -> PersistedMessage {
        PersistedMessage(deviceProfileID: "lab", kind: .direct, peerPublicKeyHex: peer.hexString,
                         text: text, senderTimestamp: .now, isOutgoing: false)
    }

    @Test(arguments: ["IE4:a:1:3:4:4:6", "VE3:a:1:3:3"])
    func staleDiscardAndTimeout(_ text: String) async throws {
        let offer = try #require(PeerMediaOffer(message(text)))
        let download = PeerMediaDownload(retention: .milliseconds(250))
        let all = download.requestedIndices(for: offer)
        download.start(offer, reviewed: all)
        #expect(download.phase == .unavailable)
        let previous = try #require(download.parts?.transferID)
        download.discard(transferID: previous)
        #expect(download.phase == .idle && download.expiresAt == nil)
        download.start(offer, reviewed: all)
        let replacement = try #require(download.parts?.transferID)
        #expect(previous != replacement)
        download.discard(transferID: previous)
        #expect(download.parts?.transferID == replacement)
        #expect(download.expiresAt != nil)
        for _ in 0..<100 where download.phase != .idle {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(download.phase == .idle && download.parts == nil)
        #expect(download.expiresAt == nil)
    }

    @Test func restrictedOffers() throws {
        for text in ["VE3:a:1:4:0", "VE3:a:1:4:v", "VE3:a:1:24:4", "IE4:a:1:3:4:4:2", "IE4:a:1:1:4:4:4t",
                     "IE4:a:1:3l:4:4:aa", "IE4:a:1:1:zzz:4:6", "IE4:a:1:0:4:4:6"] {
            #expect(PeerMediaOffer(message(text)) == nil)
        }
        let row = message()
        row.isOutgoing = true
        #expect(PeerMediaOffer(row) == nil)
        row.isOutgoing = false
        row.peerPublicKeyHex = "010203040506"
        #expect(PeerMediaOffer(row) == nil)
        row.peerPublicKeyHex = peer.hexString
        row.kindRawValue = MessageKind.channel.rawValue
        #expect(PeerMediaOffer(row) == nil)
    }

    @Test func verifyDestination() throws {
        let offer = try #require(PeerMediaOffer(message()))
        for path: UInt8 in [0, 64, 128, 1, 65, 192, 255] {
            #expect(PeerMediaDownload.eligible(key: peer, type: .chat, path: path, offer: offer) == (path % 64 == 0 && path < 192))
        }
        #expect(!PeerMediaDownload.eligible(key: local, type: .chat, path: 0, offer: offer))
        #expect(!PeerMediaDownload.eligible(key: peer, type: .room, path: 0, offer: offer))
        #expect(!PeerMediaDownload.eligible(key: peer, type: .repeater, path: 0, offer: offer))
    }

    @Test func binaryRecovery() throws {
        let offer = try #require(PeerMediaOffer(message()))
        var state = PeerMediaParts(offer: offer)
        #expect(state.request(identity: peer) == nil)
        #expect(state.request(identity: Data()) == nil)
        #expect(state.request(identity: local) == Data([105,0,0,0,10,0,1,1,1,1,1,1,0]))
        for bad in [[UInt8](), [73,0,0,0,10,1], [73,0,0,0,11,1,1], [73,0,0,0,10,3,1],
                    [73,0,0,0,10,1,1,2,3,4,5], [86,0,0,0,10,0,1]] {
            let accepted = state.accept(Data(bad))
            #expect(!accepted)
        }
        let accepted = state.accept(Data([73,0,0,0,10,1,3,4]))
        let duplicate = state.accept(Data([73,0,0,0,10,1,9,9]))
        #expect(accepted && !duplicate)
        #expect(state.request(identity: local) == Data([105,0,0,0,10,1,1,1,1,1,1,1,2,0,2]))
        _ = state.accept(Data([73,0,0,0,10,2,5,6]))
        _ = state.accept(Data([73,0,0,0,10,0,1]))
        #expect(state.complete == nil)
        _ = state.accept(Data([73,0,0,0,10,0,1,2]))
        #expect(state.complete == Data([1,2,3,4,5,6]))
        #expect(state.request(identity: local) == nil)
        #expect(offer.preview(Data(repeating: 0, count: 6)) == nil)
    }

    @Test(arguments: [false, true]) func recoveryThroughCompanion(voice: Bool) async throws {
        let chunks: [Data]
        let row: PersistedMessage
        if voice {
            chunks = Array(repeating: Data(repeating: 0x55, count: 150), count: 3)
            row = message("VE3:a:1:3:3")
        } else {
            let bitmap = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let image = try #require(bitmap.makeImage())
            let bytes = NSMutableData()
            let target = try #require(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(target, image, nil)
            try #require(CGImageDestinationFinalize(target))
            let data = bytes as Data
            chunks = stride(from: 0, to: data.count, by: 150).map { Data(data.dropFirst($0).prefix(150)) }
            let suffix = "\(String(chunks.count, radix: 36)):4:4:\(String(data.count, radix: 36))"
            row = message("IE4:a:1:" + suffix)
            let wrong = try #require(PeerMediaOffer(message("IE4:a:0:" + suffix)))
            #expect(wrong.preview(data) == nil)
        }
        let offer = try #require(PeerMediaOffer(row))
        let store = try ModelContainer(for: PersistedMessage.self, MessageReaction.self, PersistedContact.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = store.mainContext
        context.insert(row)
        func addContact(_ key: Data) -> PersistedContact {
            let contact = PersistedContact(id: key.hexString, deviceProfileID: "lab", publicKeyHex: key.hexString,
                typeRawValue: 1, flagsRawValue: 0, advertisedName: "Lab", lastAdvertisement: .now,
                lastModified: .now, latitude: 0, longitude: 0, outPathLength: 0, outPathHex: "")
            context.insert(contact)
            return contact
        }
        let contact = addContact(peer)
        let ambiguous = addContact(peer.prefix(6) + Data(repeating: 3, count: 26))
        try context.save()
        #expect(!offer.stillAvailable(in: context))
        context.delete(ambiguous)
        try context.save()
        contact.isBlocked = true
        #expect(!offer.stillAvailable(in: context))
        contact.isBlocked = false
        #expect(offer.stillAvailable(in: context))
        let transport = MockTransport()
        let session = MeshCoreSession(transport: transport)
        let download = PeerMediaDownload(idle: .milliseconds(500))
        var requests = [Data]()
        let driver = Task { @MainActor in
            var processed = 0
            while !Task.isCancelled {
                for packet in await transport.sentData.dropFirst(processed) {
                    processed += 1
                    switch packet.first {
                    case CommandCode.appStart.rawValue:
                        await transport.simulateReceive(SessionReadinessTests.makeSelfInfoPacket())
                    case CommandCode.getContactByKey.rawValue:
                        #expect(Data(packet.dropFirst()) == peer)
                        var response = Data([ResponseCode.contact.rawValue]) + peer
                        response.append(contentsOf: [1,0,0])
                        response.append(Data(repeating: 0, count: 112))
                        await transport.simulateReceive(response)
                    case CommandCode.sendRawData.rawValue:
                        requests.append(packet)
                        await transport.simulateOK()
                        for index in chunks.indices.reversed() where (index == 1) == (requests.count == 2) {
                            let frame = Data([0x84,0,0,255,voice ? 86 : 73,0,0,0,10,UInt8(index)]) + chunks[index]
                            await transport.simulateReceive(frame)
                        }
                    default: break
                    }
                }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { driver.cancel(); download.reset() }
        try await session.start()
        download.attach(session, profile: "lab", context: context)
        #expect(requests.isEmpty)
        for goal in [PeerMediaDownload.Phase.paused, .ready] {
            download.start(offer, reviewed: download.requestedIndices(for: offer))
            download.start(offer, reviewed: download.requestedIndices(for: offer))
            for _ in 0..<300 {
                if download.phase == goal { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(download.phase == goal)
        }
        #expect(requests == [Data([25,0,voice ? 114 : 105,0,0,0,10,0,1,1,1,1,1,1,0]),
                             Data([25,0,voice ? 114 : 105,0,0,0,10,1,1,1,1,1,1,1,1,1])])
        if voice {
            #expect(download.playback.duration == 3)
            #expect(!download.playback.playing)
            #expect(download.preview == nil)
        } else {
            #expect(download.preview?.width == 4)
        }
        download.cancel()
        // Interrupt an active transfer, then inject a late fragment from that session.
        download.start(offer, reviewed: download.requestedIndices(for: offer))
        for _ in 0..<300 {
            if requests.count == 3 && download.parts?.parts.isEmpty == false { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(download.phase == .receiving)
        try #require(download.parts?.parts.isEmpty == false)
        download.reset()
        let late = Data([0x84,0,0,255,voice ? 86 : 73,0,0,0,10,1]) + chunks[1]
        await transport.simulateReceive(late)
        try await Task.sleep(for: .milliseconds(50))
        #expect(download.phase == .idle && download.parts == nil && download.expiresAt == nil)
        download.attach(session, profile: "lab", context: context)
        #expect(download.requestedIndices(for: offer).count == chunks.count)
        download.start(offer, reviewed: download.requestedIndices(for: offer))
        download.reset()
        try await Task.sleep(for: .milliseconds(50))
        #expect(download.parts == nil && download.preview == nil)
        #expect(requests.count == 3)
        #expect(download.playback.duration == 0)
        await session.stop()
    }
}
