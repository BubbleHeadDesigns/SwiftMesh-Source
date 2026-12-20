//
//  MeshCoreUplinkService.swift
//  SwiftMesh
//
//  Opt-in packet-logger uplink: publishes every packet the connected node
//  hears to the configured public MeshCore MQTT broker (Settings > MeshCore
//  MQTT Network), the way an observer repeater running a packet logger
//  does, so the network's coverage maps and analyzers can see this node's
//  receptions. One-way: nothing from the broker enters the mesh.
//
//  Topics follow the broker's published contract
//  (github.com/michaelhart/meshcore-mqtt-broker):
//  `meshcore/{IATA}/{PUBLIC_KEY}/packets` and `.../status`. Every payload is
//  JSON carrying `origin_id` = this node's public key. The packet fields
//  match the documented examples of the common logger
//  (github.com/Cisien/meshcoretomqtt): string values, `route` F or D, raw
//  packet hex. The packet hash is left out on purpose: the documented
//  hash is the firmware's, and the one SwiftMesh computes for its own
//  repeat detection isn't the same, so sending it would mislead the
//  analyzer's de-duplication.
//
//  `status` is retained "online" with a retained "offline" Last Will, so it
//  stays accurate when the app is killed or the network drops.
//
//  Runs only while SwiftMesh is running and a node is connected. On iOS
//  that's the foreground plus the background windows CoreBluetooth wakes
//  the app for; packets heard while iOS has the app suspended aren't
//  uploaded. Mirrors MQTTBridgeService's shape (periodic loop, weak
//  `shared` reference instead of environment injection, see that file).
//

import Foundation
import MeshCore
import Observation

@MainActor
@Observable
final class MeshCoreUplinkService {
    private static weak var activeInstance: MeshCoreUplinkService?
    static var shared: MeshCoreUplinkService? { activeInstance }

    /// How often new packets are collected and published.
    private static let publishInterval: Duration = .seconds(2)
    /// Reconnect this long before a node-signed token expires.
    private static let tokenRefreshAge: TimeInterval = MeshCoreAuthToken.defaultLifetime - 60 * 60
    /// At most this many packets per publish pass, so a backlog after a
    /// stall can't flood the broker.
    private static let maxPacketsPerPass = 200
    /// Re-send "online" this often, as the reference logger does, so the
    /// analyzer keeps listing this node as an active observer.
    private static let statusInterval: TimeInterval = 5 * 60

    private let hub: DeviceHub
    private var loopTask: Task<Void, Never>?
    private var client: MQTTClient?
    private var session: Session?

    private(set) var isConnected = false
    private(set) var lastError: String?
    private(set) var packetsSent = 0

    /// The node the open connection is authenticated as.
    private struct Session {
        let connectionID: ObjectIdentifier
        let node: MeshCoreUplinkPayload.Node
        var publicKey: Data { node.publicKey }
        let connectedAt: Date
        var statusSentAt: Date
        /// `rxPacketCount` already published (or skipped) for this node.
        var packetBaseline: Int
    }

    init(hub: DeviceHub) {
        self.hub = hub
        Self.activeInstance = self
    }

    /// Call at launch and whenever broker settings change.
    func applySettingsChanged() {
        loopTask?.cancel()
        loopTask = nil
        // Detach synchronously: the shutdown runs later, and must not close
        // a client the new loop has opened by then.
        let detached = detachConnection()
        Task { await Self.shutdown(detached, sayOffline: true) }
        lastError = nil
        guard MeshCoreBrokerSettingsStore.uplinkEnabled else { return }
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let delay = await self.tick()
                try? await Task.sleep(for: delay)
            }
        }
    }

    /// One pass: make sure we're connected as the current node, then publish
    /// whatever it heard since the last pass. Returns how long to wait.
    private func tick() async -> Duration {
        guard let connection = hub.connections.first(where: { $0.state == .connected && $0.selfInfo != nil }),
              let selfInfo = connection.selfInfo,
              let services = hub.services(for: connection)
        else {
            if isConnected { await closeConnection(sayOffline: true) }
            return .seconds(5)
        }
        let diagnostics = services.diagnostics
        let nodeConfig = services.nodeConfig
        let node = MeshCoreUplinkPayload.Node(selfInfo: selfInfo, device: connection.deviceInfo)

        let iata = MeshCoreBrokerSettingsStore.iataCode
        guard MeshCoreBrokerSettingsStore.isValidIATA(iata) else {
            lastError = "Set a 3-letter IATA region code (or \"test\") to start the uplink."
            return .seconds(5)
        }

        do {
            let needsNewSession = session.map {
                $0.connectionID != ObjectIdentifier(connection)
                    || $0.publicKey != selfInfo.publicKey
                    || Date.now.timeIntervalSince($0.connectedAt) > Self.tokenRefreshAge
            } ?? true
            if client == nil || needsNewSession {
                await closeConnection(sayOffline: true)
                try await open(
                    as: node,
                    connectionID: ObjectIdentifier(connection),
                    iata: iata,
                    nodeConfig: nodeConfig,
                    baseline: diagnostics.rxPacketCount
                )
            }
            guard !Task.isCancelled else { return .zero }
            if let client, var current = session, Date.now.timeIntervalSince(current.statusSentAt) > Self.statusInterval {
                try await client.publish(
                    topic: Self.statusTopic(iata: iata, publicKey: current.publicKey),
                    payload: MeshCoreUplinkPayload.status(online: true, node: node),
                    retain: true
                )
                current.statusSentAt = .now
                session = current
            }
            try await publishNewPackets(from: diagnostics, nodeName: node.name, iata: iata)
            lastError = nil
            return Self.publishInterval
        } catch {
            guard !Task.isCancelled else { return .zero }
            await closeConnection(sayOffline: false)
            lastError = error.localizedDescription
            return .seconds(30)
        }
    }

    private func open(as node: MeshCoreUplinkPayload.Node, connectionID: ObjectIdentifier, iata: String, nodeConfig: NodeConfigService, baseline: Int) async throws {
        let topic = Self.statusTopic(iata: iata, publicKey: node.publicKey)
        let offline = MeshCoreUplinkPayload.status(online: false, node: node)
        let newClient = try await MeshCoreBrokerService.connect(
            publicKey: node.publicKey,
            sign: { @MainActor data in await nodeConfig.sign(data) },
            will: MQTTClient.Will(topic: topic, payload: offline, retain: true)
        )
        guard !Task.isCancelled else {
            await newClient.disconnect()
            throw CancellationError()
        }
        client = newClient
        // Start from what the node has heard so far: the uplink reports live
        // receptions, not a replay of the session's history.
        session = Session(connectionID: connectionID, node: node, connectedAt: .now, statusSentAt: .now, packetBaseline: baseline)
        isConnected = true
        try await newClient.publish(topic: topic, payload: MeshCoreUplinkPayload.status(online: true, node: node), retain: true)
    }

    private func publishNewPackets(from diagnostics: DiagnosticsService, nodeName: String, iata: String) async throws {
        guard let client, var current = session else { return }
        let total = diagnostics.rxPacketCount
        if total < current.packetBaseline { current.packetBaseline = total }
        let newCount = total - current.packetBaseline
        guard newCount > 0 else { return }
        let traffic = diagnostics.recentTraffic
        let packets = traffic.suffix(min(newCount, traffic.count)).suffix(Self.maxPacketsPerPass)
        current.packetBaseline = total
        session = current

        let topic = "meshcore/\(iata)/\(current.publicKey.hexString.uppercased())/packets"
        for packet in packets {
            guard !Task.isCancelled else { return }
            let payload = MeshCoreUplinkPayload.packet(packet, nodeName: nodeName, publicKey: current.publicKey)
            try await client.publish(topic: topic, payload: payload, retain: false)
            packetsSent += 1
        }
    }

    private func closeConnection(sayOffline: Bool) async {
        await Self.shutdown(detachConnection(), sayOffline: sayOffline)
    }

    private func detachConnection() -> (client: MQTTClient, session: Session?)? {
        defer {
            client = nil
            session = nil
            isConnected = false
        }
        return client.map { ($0, session) }
    }

    private static func shutdown(_ detached: (client: MQTTClient, session: Session?)?, sayOffline: Bool) async {
        guard let detached else { return }
        // A clean DISCONNECT suppresses the Last Will, so publish "offline"
        // ourselves first.
        let iata = MeshCoreBrokerSettingsStore.iataCode
        if sayOffline, let session = detached.session, MeshCoreBrokerSettingsStore.isValidIATA(iata) {
            try? await detached.client.publish(
                topic: statusTopic(iata: iata, publicKey: session.publicKey),
                payload: MeshCoreUplinkPayload.status(online: false, node: session.node),
                retain: true
            )
        }
        await detached.client.disconnect()
    }

    private static func statusTopic(iata: String, publicKey: Data) -> String {
        "meshcore/\(iata)/\(publicKey.hexString.uppercased())/status"
    }
}

/// JSON bodies for the uplink topics, kept separate so they can be tested
/// without a broker.
enum MeshCoreUplinkPayload {
    /// What the status topic says about the node, in the reference
    /// logger's field formats.
    struct Node: Sendable, Equatable {
        let name: String
        let publicKey: Data
        /// "frequency,bandwidth,SF,CR", the same as the firmware's `get radio`.
        let radio: String
        let model: String
        let firmwareVersion: String

        init(name: String, publicKey: Data, radio: String, model: String, firmwareVersion: String) {
            self.name = name
            self.publicKey = publicKey
            self.radio = radio
            self.model = model
            self.firmwareVersion = firmwareVersion
        }

        init(selfInfo: SelfInfo, device: DeviceCapabilities?) {
            name = selfInfo.name
            publicKey = selfInfo.publicKey
            radio = String(format: "%g,%g,%d,%d", selfInfo.radioFrequency, selfInfo.radioBandwidth,
                           Int(selfInfo.radioSpreadingFactor), Int(selfInfo.radioCodingRate))
            model = device.map { $0.model.isEmpty ? "unknown" : $0.model } ?? "unknown"
            firmwareVersion = device.map { [$0.version, $0.firmwareBuild].filter { !$0.isEmpty }.joined(separator: " ") }
                .flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
        }
    }

    static var clientVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return "SwiftMesh/\(version)"
    }

    static func packet(_ packet: LiveTraffic.Packet, nodeName: String, publicKey: Data) -> String {
        let entry = packet.data
        var fields: [String: String] = [
            "origin": nodeName,
            "origin_id": publicKey.hexString.uppercased(),
            "timestamp": timestampFormatter.string(from: packet.receivedAt),
            "type": "PACKET",
            "direction": "rx",
            "time": timeFormatter.string(from: packet.receivedAt),
            "date": dateFormatter.string(from: packet.receivedAt),
            "len": String(entry.rawPayload.count),
            "packet_type": String(entry.payloadTypeBits),
            "route": entry.routeType.isFlood ? "F" : "D",
            "payload_len": String(entry.packetPayload.count),
            "raw": entry.rawPayload.hexString.uppercased()
        ]
        // Whole numbers, as the firmware's own packet log prints them.
        if let snr = entry.snr { fields["SNR"] = String(Int(snr.rounded())) }
        if let rssi = entry.rssi { fields["RSSI"] = String(rssi) }
        if let path = pathDescription(entry) { fields["path"] = path }
        return json(fields)
    }

    static func status(online: Bool, node: Node) -> String {
        json([
            "status": online ? "online" : "offline",
            "timestamp": timestampFormatter.string(from: .now),
            "origin": node.name,
            "origin_id": node.publicKey.hexString.uppercased(),
            "radio": node.radio,
            "model": node.model,
            "firmware_version": node.firmwareVersion,
            "client_version": clientVersion
        ])
    }

    /// Path hops as "C2 -> E2", each hop its hash bytes in hex.
    static func pathDescription(_ entry: ParsedRxLogData) -> String? {
        guard !entry.pathNodes.isEmpty else { return nil }
        let size = max(1, decodePathLen(entry.pathLength)?.hashSize ?? 1)
        let bytes = entry.pathNodes
        let hops = stride(from: 0, to: bytes.count, by: size).map { start in
            bytes[start..<min(start + size, bytes.count)].map { String(format: "%02X", $0) }.joined()
        }
        return hops.joined(separator: " -> ")
    }

    private static func json(_ fields: [String: String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    /// UTC with an explicit offset, e.g. 2026-11-04T19:07:11.191000+00:00.
    private nonisolated(unsafe) static let timestampFormatter: DateFormatter = {
        let utc = formatter("yyyy-MM-dd'T'HH:mm:ss.SSSSSSxxx")
        utc.timeZone = TimeZone(identifier: "UTC")
        return utc
    }()
    private nonisolated(unsafe) static let timeFormatter = formatter("HH:mm:ss")
    private nonisolated(unsafe) static let dateFormatter = formatter("d/M/yyyy")
}
