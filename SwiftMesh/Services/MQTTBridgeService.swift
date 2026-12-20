//
//  MQTTBridgeService.swift
//  SwiftMesh
//
//  Optional, opt-in bridge that publishes connection status, battery, and
//  unread-count telemetry for every saved device to an MQTT broker —
//  commonly a home automation hub (Home Assistant, openHAB, Node-RED). This
//  satisfies both the "MQTT" and "Home Assistant" wishlist items with one
//  feature, matching how MQTT is actually used by the reference clients
//  that have it (mesh-client (Colorado), Sestriere, RemoteTerm, MC-WebUI):
//  a status/telemetry export, not a remote-control channel.
//
//  Scope, stated plainly: this is publish-only. SwiftMesh never subscribes
//  to inbound MQTT topics, so there is no way to send a mesh message or
//  change a setting via MQTT — only to observe SwiftMesh's own state from
//  outside. A read-write bridge would be a much larger security surface
//  (arbitrary inbound commands over a broker this app doesn't control) and
//  wasn't asked for; if that's wanted later it should be scoped separately.
//
//  Runs only while the app process is alive (foreground, or iOS's brief
//  background-execution windows) — this is a live TCP connection to a
//  broker, not something that can run reliably once iOS fully suspends the
//  app, which every other live-session feature here (BLE, widgets) already
//  works within.
//

import Foundation
import SwiftData
import Observation

@MainActor
@Observable
final class MQTTBridgeService {
    // A shared static reference, read directly rather than injected via
    // `.environment(_:)` — that fatal-errored live in this exact app for
    // ActionToastCenter (see its own doc comment): environment lookup
    // crashes when a view is evaluated in a "detached hosting context",
    // which the Settings sheet apparently is. Confirmed live here too: a
    // process sample of a hung SwiftMesh, right after opening Settings,
    // showed the main thread parked inside Swift's fatal-error reporting
    // path underneath `EnvironmentValues.subscript.getter` — the same
    // failure, just for this service instead of ActionToastCenter.
    private static weak var activeInstance: MQTTBridgeService?
    static var shared: MQTTBridgeService? { activeInstance }

    private let hub: DeviceHub
    private let modelContext: ModelContext
    private var client: MQTTClient?
    private var loopTask: Task<Void, Never>?
    private var announcedDiscoveryProfileIDs: Set<String> = []

    private(set) var lastError: String?
    private(set) var isConnected = false

    init(hub: DeviceHub, modelContext: ModelContext) {
        self.hub = hub
        self.modelContext = modelContext
        Self.activeInstance = self
    }

    /// Call once at launch and again whenever MQTT settings change (the
    /// Settings screen calls this after Save) — cheap no-op if disabled.
    func applySettingsChanged() {
        loopTask?.cancel()
        lastError = nil
        announcedDiscoveryProfileIDs.removeAll()
        // Tear down any existing client unconditionally, not just on the
        // disabled path: `ensureConnectedClient()` below returns the
        // existing client as-is whenever one is already connected, so a
        // settings change to host/port/TLS/credentials while still enabled
        // used to keep publishing over the OLD connection until the next
        // full app relaunch, silently ignoring what was just saved.
        // Captured into a local first, then `client` set to nil, before
        // handing the capture to the disconnect Task — the Task's body
        // runs later, on its own schedule, so reading `client` (rather
        // than this captured value) from inside it would already see nil
        // by the time it actually executes, making the disconnect call a
        // silent no-op.
        let oldClient = client
        client = nil
        isConnected = false
        Task { await oldClient?.disconnect() }

        guard MQTTSettingsStore.isEnabled, !MQTTSettingsStore.host.isEmpty else {
            return
        }
        startLoop()
    }

    private func startLoop() {
        loopTask?.cancel()
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.publishTick()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func publishTick() async {
        do {
            let activeClient = try await ensureConnectedClient()
            for connection in hub.connections {
                // `applySettingsChanged()` cancels this loop and tears the
                // client down mid-tick; a tick that keeps going after an
                // await would publish over (and on failure, nil out) the
                // client the NEW loop just set up.
                guard !Task.isCancelled else { return }
                try await publish(connection: connection, using: activeClient)
            }
            guard !Task.isCancelled else { return }
            lastError = nil
        } catch {
            guard !Task.isCancelled else { return }
            let failed = client
            isConnected = false
            client = nil
            lastError = error.userSentence
            await failed?.disconnect()
        }
    }

    private func ensureConnectedClient() async throws -> MQTTClient {
        if let client, isConnected { return client }
        let newClient = MQTTClient()
        try await newClient.connect(
            host: MQTTSettingsStore.host,
            port: UInt16(clamping: MQTTSettingsStore.port),
            useTLS: MQTTSettingsStore.useTLS,
            clientID: "swiftmesh-\(UUID().uuidString.prefix(8))",
            username: MQTTSettingsStore.username.isEmpty ? nil : MQTTSettingsStore.username,
            password: MQTTSettingsStore.password.isEmpty ? nil : MQTTSettingsStore.password,
            keepAliveSeconds: 60
        )
        // Settings changed while the handshake was in flight: this client
        // belongs to a superseded loop. Drop it instead of installing it.
        guard !Task.isCancelled else {
            await newClient.disconnect()
            throw CancellationError()
        }
        announcedDiscoveryProfileIDs.removeAll()
        client = newClient
        isConnected = true
        return newClient
    }

    private func publish(connection: DeviceConnection, using client: MQTTClient) async throws {
        let profileID = connection.profileID
        let prefix = MQTTSettingsStore.topicPrefix
        let base = "\(prefix)/\(sanitizedTopicSegment(profileID))"

        if MQTTSettingsStore.homeAssistantDiscovery, !announcedDiscoveryProfileIDs.contains(profileID) {
            try await publishDiscoveryConfig(profileID: profileID, displayName: connection.displayName, base: base, using: client)
            try Task.checkCancellation()
            announcedDiscoveryProfileIDs.insert(profileID)
        }

        let snapshot = RadioSnapshot(connection)
        let unread = try modelContext.fetchCount(UnreadCounter.visibleIncoming(profileID: profileID))
        for (topic, payload) in snapshot.mqttFields(unread: unread) {
            try Task.checkCancellation()
            try await client.publish(topic: "\(base)/\(topic)", payload: payload, retain: true)
        }
    }

    /// Home Assistant MQTT Discovery: one retained config topic per entity,
    /// published once per broker connection per device. HA picks these up automatically
    /// without any manual `configuration.yaml` sensor entries.
    private func publishDiscoveryConfig(profileID: String, displayName: String, base: String, using client: MQTTClient) async throws {
        let uniqueID = sanitizedTopicSegment(profileID)
        let device: [String: Any] = [
            "identifiers": [uniqueID],
            "name": displayName,
            "manufacturer": "SwiftMesh"
        ]

        func discoveryPayload(component: String, objectID: String, name: String, stateTopic: String, extra: [String: Any] = [:]) throws -> (topic: String, json: String) {
            var config: [String: Any] = [
                "name": name,
                "state_topic": stateTopic,
                "unique_id": "swiftmesh_\(uniqueID)_\(objectID)",
                "device": device
            ]
            for (key, value) in extra { config[key] = value }
            let data = try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
            let json = String(data: data, encoding: .utf8) ?? "{}"
            return ("homeassistant/\(component)/swiftmesh_\(uniqueID)/\(objectID)/config", json)
        }

        let status = try discoveryPayload(
            component: "binary_sensor", objectID: "status", name: "\(displayName) Connected",
            stateTopic: "\(base)/status",
            extra: ["payload_on": "online", "payload_off": "offline", "device_class": "connectivity"]
        )
        try Task.checkCancellation()
        try await client.publish(topic: status.topic, payload: status.json, retain: true)

        let battery = try discoveryPayload(
            component: "sensor", objectID: "battery_mv", name: "\(displayName) Battery",
            stateTopic: "\(base)/battery_mv",
            extra: ["unit_of_measurement": "mV", "device_class": "voltage", "state_class": "measurement"]
        )
        try Task.checkCancellation()
        try await client.publish(topic: battery.topic, payload: battery.json, retain: true)

        let unread = try discoveryPayload(
            component: "sensor", objectID: "unread_count", name: "\(displayName) Unread Messages",
            stateTopic: "\(base)/unread_count",
            extra: ["state_class": "measurement"]
        )
        try Task.checkCancellation()
        try await client.publish(topic: unread.topic, payload: unread.json, retain: true)
    }

    /// MQTT topics and Home Assistant unique IDs both reject characters like
    /// `:` and `/` that SwiftMesh's own profileIDs contain (e.g.
    /// `ble:9F2A...`, `wifi:192.168.1.5:5000`).
    private func sanitizedTopicSegment(_ raw: String) -> String {
        raw.map { character -> Character in
            character.isLetter || character.isNumber ? character : "_"
        }.reduce(into: "") { $0.append($1) }
    }
}

/// Shared snapshot for the bridge and the Mac status endpoint. Battery
/// readings are taken at handshake, not on each 30-second publication.
struct RadioSnapshot {
    let connected: Bool
    let millivolts: Int?
    let observedAt: Int?

    @MainActor init(_ connection: DeviceConnection) {
        self.init(connected: connection.state == .connected, level: connection.batteryInfo?.level,
                  timestamp: connection.batteryObservedAt)
    }

    init(connected: Bool, level: Int?, timestamp: Date?) {
        self.connected = connected
        if connected, let level, level > 0, let timestamp,
           let seconds = Int(exactly: timestamp.timeIntervalSince1970.rounded(.down)) {
            millivolts = level
            observedAt = seconds
        } else {
            millivolts = nil
            observedAt = nil
        }
    }

    func mqttFields(unread: Int) -> [(String, String)] {
        // A zero-byte retained publication removes an old broker value.
        [("status", connected ? "online" : "offline"),
         ("battery_mv", millivolts.map(String.init) ?? ""),
         ("battery_observed_at", observedAt.map(String.init) ?? ""),
         ("unread_count", String(unread))]
    }
}
