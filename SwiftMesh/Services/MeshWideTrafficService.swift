//
//  MeshWideTrafficService.swift
//  SwiftMesh
//
//  Map Options › Show Mesh-Wide Traffic (off by default): packets other
//  observers heard, read from the source chosen in Mesh-Wide Traffic
//  Source (MeshWideFeedSettings): a public read feed such as Comchan, a
//  custom broker, or your MeshCore MQTT Network sign-in.
//  The live traffic overlay otherwise only has what your own radio heard,
//  so every path ended at your node; these end at whichever observer heard
//  them, which shows how the rest of the mesh is connected.
//
//  It subscribes to `meshcore/{IATA}/+/packets` for the chosen regions.
//  Whether that's allowed is the broker's decision: LetsMesh-style brokers
//  give reading only to accounts the operator issues and close the
//  connection when a node's own sign-in subscribes. If the broker refuses
//  (a failed SUBACK, a refused CONNACK, or hanging up), this reports it and
//  stops; it doesn't retry in a loop or try another way.
//
//  Read-only and only while the Map is open with the option on: nothing
//  received is sent into the mesh, stored, or acted on.
//

import Foundation
import MeshCore
import Observation

@MainActor
@Observable
final class MeshWideTrafficService {
    static let shared = MeshWideTrafficService()
    static let enabledKey = "showMeshWideTraffic"

    enum Status: Equatable {
        case idle
        case connecting
        case receiving
        /// The broker wouldn't let this sign-in read other observers.
        case refused
        case needsRegion
        case needsBrokerSettings
        case failed(String)
    }

    struct ObservedPacket: Sendable {
        let receivedAt: Date
        /// Lowercase hex public key of the observer that heard it.
        let observerKeyHex: String
        let data: ParsedRxLogData
        /// Start replay when this batch first becomes visible to the map.
        fileprivate var publishedAt: Date?

        var mapPacket: LiveTraffic.Packet {
            LiveTraffic.Packet(receivedAt: receivedAt, data: data, publishedAt: publishedAt)
        }
    }

    private(set) var status: Status = .idle
    private(set) var packets: [ObservedPacket] = []
    /// Distinct observers represented in the published packet window.
    private(set) var observerCount = 0

    static let capacity = 1500
    private static let subscribeTimeout: Duration = .seconds(15)

    /// Runs until cancelled (the Map closes or the option is turned off).
    /// Packets your own node reported are skipped: the local overlay
    /// already has them.
    func run(publicKey: Data, sign: @escaping MeshCoreBrokerService.Signer) async {
        guard !Task.isCancelled else { return }
        let ownKeyHex = publicKey.hexString.lowercased()
        let source = MeshWideFeedSettings.source
        let topics: [String]
        if source == .meshCoreNetwork {
            let iata = MeshCoreBrokerSettingsStore.iataCode
            guard MeshCoreBrokerSettingsStore.isValidIATA(iata), iata.lowercased() != "test" else {
                status = .needsRegion
                return
            }
            topics = ["meshcore/\(iata.uppercased())/+/packets"]
        } else {
            guard MeshWideFeedSettings.broker != nil else {
                guard !Task.isCancelled else { return }
                status = .needsBrokerSettings
                return
            }
            topics = MeshWideFeedSettings.topics(for: MeshWideFeedSettings.regions)
        }
        while !Task.isCancelled {
            status = .connecting
            let client: MQTTClient
            do {
                client = try await Self.connect(source: source, publicKey: publicKey, sign: sign)
            } catch MQTTClient.ClientError.connackRejected(let code) where code == 4 || code == 5 {
                // MQTT 3.1.1: 4 = bad user name or password, 5 = not
                // authorized. Other codes (identifier rejected, server
                // unavailable) aren't about this login and fall through.
                guard !Task.isCancelled else { return }
                status = .refused
                return
            } catch is MeshCoreBrokerService.TestError {
                guard !Task.isCancelled else { return }
                status = .needsBrokerSettings
                return
            } catch {
                guard !Task.isCancelled else { return }
                status = .failed(error.localizedDescription)
                try? await Task.sleep(for: .seconds(60))
                continue
            }
            // Backgrounding can cancel the task during a broker handshake.
            // Never subscribe or publish a stale failure over the resumed feed.
            guard !Task.isCancelled else {
                await client.disconnect()
                return
            }
            let messages = await client.incomingMessages()
            var granted = false
            var answeredAll = true
            for topic in topics {
                guard !Task.isCancelled, let answer = await Self.subscribe(client, topic: topic) else {
                    // No answer or the broker hung up: the helper already
                    // disconnected, so an earlier granted topic can't be
                    // used either.
                    answeredAll = false
                    break
                }
                granted = granted || answer
            }
            guard !Task.isCancelled, granted, answeredAll else {
                await client.disconnect()
                // Refused, no answer, or the broker hung up when asked:
                // either way this login isn't allowed to read.
                guard !Task.isCancelled else { return }
                status = .refused
                return
            }
            status = .receiving
            for await message in messages {
                guard !Task.isCancelled else { break }
                handle(message, ownKeyHex: ownKeyHex)
            }
            flush()
            await client.disconnect()
            guard !Task.isCancelled else { break }
            status = .failed(String(localized: "Disconnected from the broker"))
            try? await Task.sleep(for: .seconds(30))
        }
        status = .idle
    }

    private static func connect(
        source: MeshWideFeedSettings.Source,
        publicKey: Data,
        sign: @escaping MeshCoreBrokerService.Signer
    ) async throws -> MQTTClient {
        guard source != .meshCoreNetwork, let broker = MeshWideFeedSettings.broker else {
            return try await MeshCoreBrokerService.connect(publicKey: publicKey, sign: sign)
        }
        let client = MQTTClient()
        do {
            try await client.connect(
                host: broker.host,
                port: broker.port,
                useTLS: broker.useTLS,
                transport: .tcp,
                clientID: "swiftmesh-\(UUID().uuidString.prefix(8))",
                username: broker.username.isEmpty ? nil : broker.username,
                password: broker.username.isEmpty ? nil : broker.password,
                keepAliveSeconds: 60
            )
        } catch {
            await client.disconnect()
            throw error
        }
        return client
    }

    /// Forgets what was received (when the option is turned off).
    func clear() {
        clearTraffic()
        status = .idle
    }

    /// Clear the legend and buffered reports without dropping the subscription.
    func clearTraffic() {
        flushTask?.cancel()
        flushTask = nil
        expiryTask?.cancel()
        expiryTask = nil
        lastFlush = .distantPast
        packets = []
        pending = []
        oldestPending = 0
        observerCount = 0
    }

    /// True if granted, false if refused, nil if the broker didn't answer
    /// in time or closed the connection.
    private static func subscribe(_ client: MQTTClient, topic: String) async -> Bool? {
        await withTaskGroup(of: Bool?.self) { group in
            group.addTask { try? await client.subscribe(topic: topic) }
            group.addTask {
                try? await Task.sleep(for: subscribeTimeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            if first == nil { await client.disconnect() }
            return first
        }
    }

    /// Held back and published at most once a second: a busy feed delivers
    /// many packets a second, and each change to `packets` redraws the map.
    /// A single broker burst can exceed the entire display window before
    /// the next tick. Overwrite the oldest pending report in constant time.
    @ObservationIgnored private var pending: [ObservedPacket] = []
    @ObservationIgnored private var oldestPending = 0
    var pendingCount: Int { pending.count }
    private var lastFlush = Date.distantPast
    /// Flushes what's pending a second after the first packet arrived, so a
    /// quiet feed's last packets still reach the map.
    private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?

    private func handle(_ message: MQTTClient.Message, ownKeyHex: String) {
        guard let packet = Self.parse(message.payload, receivedAt: .now), packet.observerKeyHex != ownKeyHex else { return }
        enqueue(packet)
    }

    func enqueue(_ packet: ObservedPacket) {
        if pending.count < Self.capacity {
            pending.append(packet)
        } else {
            pending[oldestPending] = packet
            oldestPending = (oldestPending + 1) % Self.capacity
        }
        if packet.receivedAt.timeIntervalSince(lastFlush) >= 1 {
            flush(at: packet.receivedAt)
        } else if flushTask == nil {
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.flush()
            }
        }
    }

    func flush(at now: Date = .now) {
        flushTask?.cancel()
        flushTask = nil
        guard !pending.isEmpty else { return }
        lastFlush = now
        for index in pending.indices { pending[index].publishedAt = now }
        var updated = Array(packets.suffix(Self.capacity - pending.count))
        updated.append(contentsOf: pending[oldestPending...])
        updated.append(contentsOf: pending[..<oldestPending])
        oldestPending = 0
        pending.removeAll(keepingCapacity: true)
        publish(updated, at: now)
    }

    /// A quiet or closed feed may never flush again. Keep a single deadline
    /// for the oldest report, even if a later burst evicts that report early.
    private func publish(_ reports: [ObservedPacket], at now: Date) {
        packets = reports.filter { now.timeIntervalSince($0.receivedAt) < LiveTraffic.retention }
        observerCount = Set(packets.lazy.map(\.observerKeyHex)).count
        guard expiryTask == nil, let oldest = packets.lazy.map(\.receivedAt).min() else { return }
        let delay = max(0, LiveTraffic.retention - now.timeIntervalSince(oldest))
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.expireTraffic(at: .now)
        }
    }

    func expireTraffic(at now: Date) {
        expiryTask?.cancel()
        expiryTask = nil
        publish(packets, at: now)
    }

    /// One observer's packet report, in the format observers publish
    /// (github.com/Cisien/meshcoretomqtt): `origin_id` (observer key),
    /// `raw` (packet hex), optional `SNR`/`RSSI` as strings or numbers.
    /// Anything else, or anything malformed, is ignored.
    nonisolated static func parse(_ payload: Data, receivedAt: Date) -> ObservedPacket? {
        guard let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let origin = json["origin_id"] as? String, origin.count == 64,
              let rawHex = json["raw"] as? String,
              let raw = Data(hexString: rawHex), !raw.isEmpty
        else { return nil }
        if let type = json["type"] as? String, type.uppercased() != "PACKET" { return nil }
        if let direction = json["direction"] as? String, direction.lowercased() != "rx" { return nil }
        func number(_ key: String) -> Double? {
            if let value = json[key] as? Double { return value }
            if let value = json[key] as? String { return Double(value) }
            return nil
        }
        guard let data = RxLogParser.parse(snr: number("SNR"), rssi: number("RSSI").map { Int($0) }, payload: raw) else { return nil }
        return ObservedPacket(receivedAt: receivedAt, observerKeyHex: origin.lowercased(), data: data)
    }
}
