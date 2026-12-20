import CVoice
import Foundation
import ImageIO
import MeshCore
import Observation
import SwiftData

enum DirectMediaKind: Sendable {
    case voice, photo

    var requestMagic: UInt8 { self == .voice ? 0x72 : 0x69 }
    var dataMagic: UInt8 { self == .voice ? 0x56 : 0x49 }
    var maxPieces: Int { self == .voice ? 75 : 128 }
}

protocol OutgoingMedia: Sendable {
    var id: UInt32 { get }
    var kind: DirectMediaKind { get }
    var packets: [Data] { get }
    var announcement: String { get }
}

struct OutgoingPhoto: OutgoingMedia {
    static let pieceSize = 152
    let kind = DirectMediaKind.photo
    let id: UInt32
    let width: Int
    let height: Int
    let packets: [Data]
    var byteCount: Int { packets.reduce(0) { $0 + $1.count } }

    var announcement: String {
        "IE4:" + [Int(id), 1, packets.count, width, height, byteCount]
            .map { String($0, radix: 36) }.joined(separator: ":")
    }

    init?(input: Data, id: UInt32 = .random(in: 1...UInt32.max)) {
        guard let jpeg = ImageTransferService.prepareJPEG(from: input, maxBytes: Self.pieceSize * kind.maxPieces),
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        self.id = id
        width = image.width
        height = image.height
        packets = stride(from: 0, to: jpeg.count, by: Self.pieceSize).map {
            Data(jpeg.dropFirst($0).prefix(Self.pieceSize))
        }
    }

    var preview: CGImage? {
        guard let source = CGImageSourceCreateWithData(packets.reduce(Data(), +) as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

struct OutgoingVoice: OutgoingMedia {
    let kind = DirectMediaKind.voice
    let id: UInt32
    let spec: PeerVoice
    let packets: [Data]

    var announcement: String {
        "VE3:" + [Int(id), Int(spec.mode), packets.count, spec.seconds]
            .map { String($0, radix: 36) }.joined(separator: ":")
    }

    init?(samples: [Int16], mode: UInt8, id: UInt32 = .random(in: 1...UInt32.max)) {
        guard (1...240_000).contains(samples.count),
              let spec = PeerVoice(mode: mode, seconds: (samples.count + 7999) / 8000, packets: 1)
        else { return nil }
        let capacity = spec.maxBytes / spec.stride * spec.samples
        var packets: [Data] = []
        for start in Swift.stride(from: 0, to: samples.count, by: capacity) {
            guard !Task.isCancelled else { return nil }
            let slice = samples[start..<min(start + capacity, samples.count)]
            let frames = (slice.count + spec.samples - 1) / spec.samples
            var padded = Array(slice)
            padded.append(contentsOf: repeatElement(0, count: frames * spec.samples - slice.count))
            var bytes = [UInt8](repeating: 0, count: frames * spec.stride)
            let length = sm_encode_voice(mode, padded, padded.count, &bytes, frames * spec.stride)
            guard length == bytes.count else { return nil }
            packets.append(Data(bytes))
        }
        guard packets.count <= 75 else { return nil }
        self.id = id
        self.spec = spec
        self.packets = packets
    }

}

extension OutgoingMedia {
    var sessionBytes: Data { withUnsafeBytes(of: id.bigEndian) { Data($0) } }

    func frame(_ index: Int) -> Data {
        Data([kind.dataMagic]) + sessionBytes + Data([UInt8(index)]) + packets[index]
    }

    /// The prefix filters unrelated requests. It cannot authenticate a listener.
    func requested(_ payload: Data, peer: Data) -> [Int]? {
        guard peer.count == 32, (13...(13 + kind.maxPieces)).contains(payload.count) else { return nil }
        let bytes = [UInt8](payload)
        guard bytes[0] == kind.requestMagic, Data(bytes[1...4]) == sessionBytes,
              bytes[6...11].elementsEqual(peer.prefix(6)),
              Int(bytes[12]) == bytes.count - 13 else { return nil }
        if bytes[5] == 0 { return bytes[12] == 0 ? Array(packets.indices) : nil }
        let indices = bytes.dropFirst(13).map(Int.init)
        guard bytes[5] == 1, !indices.isEmpty, Set(indices).count == indices.count,
              indices.allSatisfy(packets.indices.contains) else { return nil }
        return indices.sorted()
    }

    func airtime(_ indices: [Int], radio: SelfInfo) -> Double? {
        var total = 0.0
        for index in indices {
            guard packets.indices.contains(index),
                  let cost = LoRaAirtime(bytes: packets[index].count + 6, bandwidthKHz: radio.radioBandwidth,
                                         sf: Int(radio.radioSpreadingFactor), codingRate: Int(radio.radioCodingRate))
            else { return nil }
            total += cost.milliseconds
        }
        return total / 1000
    }
}

struct MediaTarget {
    let profile: String
    let identity: Data
    let peer: Data

    @MainActor func valid(in context: ModelContext) -> Bool {
        guard identity.count == 32, peer.count == 32, identity.prefix(6) != peer.prefix(6) else { return false }
        let profileID = profile
        let query = FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.deviceProfileID == profileID })
        guard let all = try? context.fetch(query) else { return false }
        let prefix = peer.prefix(6).hexString.lowercased()
        let matches = all.filter { $0.publicKeyHex.lowercased().hasPrefix(prefix) }
        guard matches.count == 1, let match = matches.first else { return false }
        return !match.isBlocked && match.typeRawValue == ContactType.chat.rawValue &&
            Data(hexString: match.publicKeyHex) == peer
    }

    func verify(_ session: MeshCoreSession) async throws -> SelfInfo {
        try Task.checkCancellation()
        guard let info = await session.currentSelfInfo, info.publicKey == identity,
              let contact = try await session.getContact(publicKey: peer),
              contact.publicKey == peer, contact.type == .chat,
              decodePathLen(contact.outPathLength)?.hopCount == 0,
              await session.currentSelfInfo?.publicKey == identity else {
            throw MeshCoreError.invalidInput("Media needs a nearby contact on this radio")
        }
        try Task.checkCancellation()
        return info
    }
}

/// One temporary offer per attached radio. Receiving raw data never triggers a write.
@MainActor @Observable
final class MediaSharing {
    struct Request: Identifiable {
        let id = UUID()
        let indices: [Int]
    }

    private(set) var messageID: UUID?
    private(set) var pending: Request?
    private(set) var sent = 0
    private(set) var total = 0
    private(set) var sending = false
    private(set) var failed = false
    private var attachment: (any OutgoingMedia)?
    private var target: MediaTarget?
    private weak var session: MeshCoreSession?
    private weak var context: ModelContext?
    private var listener: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private(set) var expiresAt: Date?
    var kind: DirectMediaKind? { attachment?.kind }
    var recipient: Data? { target?.peer }
    private var deadline = ContinuousClock.now

    func cache(_ attachment: any OutgoingMedia, message: PersistedMessage, target: MediaTarget,
               session: MeshCoreSession, context: ModelContext, stream: AsyncStream<MeshEvent>,
               lifetime: Duration = .seconds(600)) {
        clear()
        self.attachment = attachment
        self.target = target
        self.session = session
        self.context = context
        messageID = message.id
        deadline = .now + lifetime
        expiresAt = Date.now.addingTimeInterval(lifetime / .seconds(1))
        expiry = Task { [weak self, deadline] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            if !Task.isCancelled { self?.clear() }
        }
        listener = Task { [weak self] in
            for await event in stream {
                guard !Task.isCancelled, let self else { return }
                if case .rawData(let raw) = event { self.receive(raw.payload) }
            }
            if !Task.isCancelled { self?.clear() }
        }
    }

    private func available() -> Bool {
        guard let context, let target, let attachment, let id = messageID, ContinuousClock.now < deadline,
              let message = try? context.fetch(FetchDescriptor<PersistedMessage>(predicate: #Predicate { $0.id == id })).first,
              !message.isDeletedLocally, message.isOutgoing, message.kind == .direct,
              message.text == attachment.announcement, message.deviceProfileID == target.profile,
              let hex = message.peerPublicKeyHex, Data(hexString: hex) == target.peer else { return false }
        return target.valid(in: context)
    }

    private func receive(_ payload: Data) {
        guard !sending, pending == nil, let attachment, let target,
              let indices = attachment.requested(payload, peer: target.peer), available() else { return }
        pending = Request(indices: indices)
    }

    func airtime(_ request: Request, radio: SelfInfo) -> Double? {
        attachment?.airtime(request.indices, radio: radio)
    }

    func decline() { pending = nil }

    func approve(_ request: Request) {
        guard pending?.id == request.id, !sending, let attachment, let session, let target else { return }
        pending = nil
        failed = false
        sending = true
        total = request.indices.count
        sent = 0
        writer = Task { [weak self] in
            defer { if !Task.isCancelled { self?.sending = false } }
            do {
                guard self?.available() == true else { throw CancellationError() }
                let radio = try await target.verify(session)
                for (offset, index) in request.indices.enumerated() {
                    if offset > 0 {
                        let prior = request.indices[offset - 1]
                        let seconds = attachment.airtime([prior], radio: radio) ?? 1
                        try await Task.sleep(for: .seconds(max(0.35, seconds * 1.2)))
                    }
                    try Task.checkCancellation()
                    guard self?.available() == true else { throw CancellationError() }
                    try await session.sendZeroHopRaw(attachment.frame(index), expectedIdentity: target.identity)
                    try Task.checkCancellation()
                    self?.sent += 1
                }
            } catch {
                if !Task.isCancelled { self?.failed = true }
            }
        }
    }

    func stopSharing(messageID: UUID) {
        guard self.messageID == messageID else { return }
        clear()
    }

    func clear() {
        listener?.cancel()
        writer?.cancel()
        expiry?.cancel()
        listener = nil
        writer = nil
        expiry = nil
        messageID = nil
        expiresAt = nil
        attachment = nil
        session = nil
        context = nil
        target = nil
        pending = nil
        sent = 0
        total = 0
        sending = false
        failed = false
    }
}
