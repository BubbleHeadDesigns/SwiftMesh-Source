import Foundation
import ImageIO
import MeshCore
import Observation
import SwiftData

/// MeshCore SAR IE4 and VE3. Raw fragments have no authenticated origin or content hash.
struct PeerMediaOffer: Equatable {
    let id: UUID
    let profile: String
    let peer: Data
    let sessionID: Data
    let count: Int
    let content: PeerMediaAnnouncement
    let voice: PeerVoice?

    init?(_ message: PersistedMessage) {
        guard message.kind == .direct, !message.isOutgoing, !message.isDeletedLocally,
              let hex = message.peerPublicKeyHex, hex.utf8.count == 64,
              let peer = Data(hexString: hex), peer.count == 32,
              let content = PeerMediaAnnouncement.parse(message.text, channelSender: false)
        else { return nil }
        let fields = message.text.split(separator: ":")
        // Bound the entire missing list to one control packet, even for sparse losses.
        guard let sid = UInt32(fields[1], radix: 36),
              let count = Int(fields[3], radix: 36), count <= 128 else { return nil }
        switch content {
        case let .image(_, width, height, bytes):
            guard (count...count * 172).contains(bytes), width <= 2048, height <= 2048 else { return nil }
            voice = nil
        case .voice(let seconds):
            guard let mode = UInt8(fields[2], radix: 36),
                  let spec = PeerVoice(mode: mode, seconds: seconds, packets: count) else { return nil }
            voice = spec
        }
        self.content = content
        id = message.id
        profile = message.deviceProfileID
        self.peer = peer
        sessionID = withUnsafeBytes(of: sid.bigEndian) { Data($0) }
        self.count = count
    }

    // A direct message resolves a six-byte prefix. Refuse ambiguous or stale records,
    // including when a contact was blocked after the announcement arrived.
    @MainActor func stillAvailable(in context: ModelContext) -> Bool {
        let profileID = profile
        let messageID = id
        let rows = FetchDescriptor<PersistedMessage>(predicate: #Predicate { $0.id == messageID })
        let contacts = FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.deviceProfileID == profileID })
        guard let row = try? context.fetch(rows).first, PeerMediaOffer(row) == self,
              let all = try? context.fetch(contacts) else { return false }
        let prefix = peer.prefix(6).hexString
        let matches = all.filter { $0.publicKeyHex.lowercased().hasPrefix(prefix.lowercased()) }
        guard matches.count == 1, let match = matches.first else { return false }
        return !match.isBlocked && Data(hexString: match.publicKeyHex) == peer
    }

    nonisolated func preview(_ data: Data) -> CGImage? {
        guard case let .image(format, width, height, bytes) = content,
              data.count == bytes, let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetType(source) as String? == (format == "JPEG" ? "public.jpeg" : "public.avif"),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == width,
              properties[kCGImagePropertyPixelHeight] as? Int == height else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 768,
            kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        return image
    }
}

struct PeerMediaParts {
    // A new download of the same chat message must have a fresh identity.
    let transferID = UUID()
    let offer: PeerMediaOffer
    private(set) var parts: [Int: Data] = [:]
    private var size = 0

    var missing: [UInt8] {
        (0..<offer.count).compactMap { parts[$0] == nil ? UInt8($0) : nil }
    }

    func request(identity: Data) -> Data? {
        guard identity.count == 32, identity != offer.peer, parts.count < offer.count else { return nil }
        let indices = parts.isEmpty ? [] : missing
        var frame = Data([offer.voice == nil ? 0x69 : 0x72]) + offer.sessionID
        frame.append(indices.isEmpty ? 0 : 1)
        frame.append(identity.prefix(6))
        frame.append(UInt8(indices.count))
        frame.append(contentsOf: indices)
        return frame
    }

    mutating func accept(_ packet: Data) -> Bool {
        guard (7...178).contains(packet.count), packet.first == (offer.voice == nil ? 0x49 : 0x56),
              packet.dropFirst().prefix(4) == offer.sessionID else { return false }
        let index = Int(packet[packet.startIndex + 5])
        guard index < offer.count, parts[index] == nil else { return false }
        let remaining = offer.count - parts.count - 1
        let nextSize = size + packet.count - 6
        if let voice = offer.voice {
            guard voice.accepts(bytes: packet.count - 6),
                  (nextSize / voice.stride + remaining) * voice.samples <= 30 * 8000 else { return false }
        } else if case .image(_, _, _, let bytes) = offer.content {
            guard (remaining...remaining * 172).contains(bytes - nextSize) else { return false }
        }
        parts[index] = Data(packet.dropFirst(6))
        size = nextSize
        return true
    }

    var complete: Data? {
        guard parts.count == offer.count else { return nil }
        var data = Data()
        for index in 0..<offer.count {
            guard let part = parts[index] else { return nil }
            data.append(part)
        }
        return data
    }
}

@MainActor @Observable
final class PeerMediaDownload {
    enum Phase: Equatable {
        case idle, checking, receiving, decoding, ready, paused, unavailable, invalid
    }
    private(set) var phase = Phase.idle
    private(set) var expiresAt: Date?
    private(set) var parts: PeerMediaParts?
    let sharing = MediaSharing()
    let playback = PeerVoicePlayback()
    private(set) var preview: CGImage?
    private weak var session: MeshCoreSession?
    private var profile = ""
    private weak var context: ModelContext?
    private var worker: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var identity: Data?

    private let idle: Duration
    private let retention: Duration

    init(idle: Duration = .seconds(120), retention: Duration = .seconds(600)) {
        self.idle = idle
        self.retention = retention
    }

    func attach(_ session: MeshCoreSession, profile: String, context: ModelContext) {
        reset()
        self.context = context
        self.session = session
        self.profile = profile
    }

    func reset() {
        sharing.clear()
        cancel()
        session = nil
        context = nil
        profile = ""
    }

    func discard(transferID: UUID) {
        guard parts?.transferID == transferID else { return }
        cancel()
    }

    func cancel() {
        worker?.cancel()
        timer?.cancel()
        expiresAt = nil
        worker = nil
        timer = nil
        parts = nil
        identity = nil
        playback.clear()
        preview = nil
        phase = .idle
    }

    static func eligible(key: Data, type: ContactType, path: UInt8, offer: PeerMediaOffer) -> Bool {
        key == offer.peer && type == .chat && decodePathLen(path)?.hopCount == 0
    }

    func requestedIndices(for offer: PeerMediaOffer) -> [UInt8] {
        if let parts, parts.offer == offer, phase != .invalid { return parts.missing }
        return (0..<offer.count).map { UInt8($0) }
    }

    func start(_ offer: PeerMediaOffer, reviewed: [UInt8]) {
        // An expired partial download must never turn a repair into a full request.
        guard !reviewed.isEmpty, reviewed == requestedIndices(for: offer) else { return }
        guard parts == nil || (parts?.offer == offer && [.paused, .unavailable, .invalid].contains(phase)) else { return }
        if parts == nil || phase == .invalid { parts = PeerMediaParts(offer: offer) }
        timer?.cancel()
        expiresAt = nil
        phase = .checking
        guard let session, profile == offer.profile, let context, offer.stillAvailable(in: context) else {
            stop(.unavailable)
            return
        }
        worker = Task { [weak self] in
            do {
                guard let local = await session.currentSelfInfo?.publicKey,
                      let contact = try await session.getContact(publicKey: offer.peer),
                      Self.eligible(key: contact.publicKey, type: contact.type, path: contact.outPathLength, offer: offer)
                else { throw MeshCoreError.invalidInput("No zero-hop chat contact") }
                let stream = await session.events(filter: .eventType { if case .rawData = $0 { true } else { false } })
                try Task.checkCancellation()
                guard let request = self?.prepare(identity: local) else {
                    throw MeshCoreError.invalidInput("Identity changed")
                }
                try await session.sendZeroHopRaw(request, expectedIdentity: local)
                for await event in stream {
                    guard !Task.isCancelled, let self else { return }
                    if case .rawData(let raw) = event, self.receive(raw.payload) { return }
                }
                if !Task.isCancelled { self?.stop(.paused) }
            } catch {
                if !Task.isCancelled { self?.stop(.unavailable) }
            }
        }
    }

    private func prepare(identity local: Data) -> Data? {
        guard let context, let parts, parts.offer.stillAvailable(in: context),
              identity == nil || identity == local, let request = parts.request(identity: local) else { return nil }
        identity = local
        phase = .receiving
        scheduleExpiry()
        return request
    }

    private func scheduleExpiry() {
        timer?.cancel()
        expiresAt = nil
        let receiving = phase == .receiving
        let delay = receiving ? idle : retention
        let deadline = ContinuousClock.now + delay
        expiresAt = Date.now.addingTimeInterval(delay / .seconds(1))
        timer = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            if receiving { self?.stop(.paused) } else { self?.cancel() }
        }
    }

    private func stop(_ state: Phase) {
        worker?.cancel()
        phase = state
        scheduleExpiry()
    }

    private func receive(_ packet: Data) -> Bool {
        guard phase == .receiving, parts?.accept(packet) == true else { return false }
        guard let parts, parts.parts.count == parts.offer.count else { scheduleExpiry(); return false }
        timer?.cancel()
        expiresAt = nil
        phase = .decoding
        worker = Task { [weak self] in
            let decode = Task.detached(priority: .utility) { () -> (CGImage?, Data?) in
                if let voice = parts.offer.voice {
                    let ordered = (0..<parts.offer.count).compactMap { parts.parts[$0] }
                    return (nil, voice.wave(ordered))
                }
                return (parts.complete.flatMap(parts.offer.preview), nil)
            }
            let (image, wave) = await withTaskCancellationHandler {
                await decode.value
            } onCancel: { decode.cancel() }
            guard let self, !Task.isCancelled else { return }
            self.preview = image
            let ready = image != nil || wave.map(self.playback.load) == true
            self.phase = ready ? .ready : .invalid
            self.scheduleExpiry()
        }
        return true
    }
}
