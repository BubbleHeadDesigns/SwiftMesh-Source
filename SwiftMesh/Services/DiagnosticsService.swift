//
//  DiagnosticsService.swift
//  SwiftMesh
//
//  Phase 7: RX log, stats, ping, trace path. The RX log is an in-memory
//  ring buffer rather than SwiftData since it can be a high-rate stream on
//  a busy mesh. Formatted log lines are also appended to PersistentLogStore
//  (size-capped files), which is what the log analyzer and export read.
//

import Foundation
import MeshCore
#if os(iOS)
import UIKit
#endif

struct RXHealthSummary: Sendable {
    let score: Int
    let sampleCount: Int
    let averageSNR: Double?
    let averageRSSI: Double?
    let repeatedReceptionCount: Int

    var label: String {
        switch score {
        case 80...: "Strong"
        case 60...: "Usable"
        case 40...: "Marginal"
        default: "Weak"
        }
    }
}

@MainActor
@Observable
final class DiagnosticsService {
    private static let rxLogCapacity = 500
    private static let eventLogCapacity = 500
    private static let radioHistoryCapacity = 180
    private static let traceHistoryCapacity = 12
    private static let logFlushInterval: Duration = .milliseconds(250)

    private(set) var rxLog: [ParsedRxLogData] = []
    /// When packets were received over the last `rxReceiveTimeWindow`
    /// (one entry per RX log packet), for the Spectrum screen's rate.
    private(set) var rxReceiveTimes: [Date] = []
    /// Packets heard since this service started; only ever goes up, so a
    /// change means a new packet (`rxReceiveTimes.count` also drops as old
    /// entries age out). Drives the Dashboard radar's pulse.
    private(set) var rxPacketCount = 0
    private static let rxReceiveTimeWindow: TimeInterval = 15 * 60
    /// Packets heard within `LiveTraffic.retention`, with when, for the
    /// map's live traffic overlay.
    private(set) var recentTraffic: [LiveTraffic.Packet] = []
    private static let recentTrafficCapacity = 1000
    /// A clear can split a 250 ms RX batch. Preserve those entries for
    /// diagnostics and the uplink, but hide the pre-clear portion on the map.
    private var mapClearedThrough = 0
    var mapTraffic: [LiveTraffic.Packet] {
        let visible = max(0, rxPacketCount - mapClearedThrough)
        return visible >= recentTraffic.count ? recentTraffic : Array(recentTraffic.suffix(visible))
    }
    private(set) var coreStats: CoreStats?
    private(set) var radioStats: RadioStats?
    private(set) var packetStats: PacketStats?
    private(set) var battery: BatteryInfo?
    /// When `refreshStats()` last completed, so the Live Activity can tell
    /// whether its RSSI/SNR/noise numbers need fetching again.
    private(set) var statsUpdatedAt: Date?
    private(set) var lastPingResult: String?
    private(set) var lastTrace: TraceInfo?
    /// Public key (hex) of the contact `lastTrace` was sent to — the route's
    /// far end, which the trace itself doesn't name. The map uses it to draw
    /// the last hop.
    private(set) var lastTraceTargetKeyHex: String?
    private(set) var lastError: String?
    private(set) var discoveredNodes: [DiscoverResponse] = []
    private(set) var isDiscovering = false
    private(set) var radioHistory: [RadioHistorySample] = []
    private(set) var isMonitoringRadio = false
    private(set) var lastTraceAverage: TraceAverage?
    private(set) var traceSignalHistory: [TraceSignalObservation] = []
    private(set) var telemetryPushEnabled = false
    private(set) var telemetryPushStatus: String?
    private(set) var telemetryPushNeedsAttention = false
    private(set) var telemetryExpiresAt: Date?
    private var expiryTask: Task<Void, Never>?
    private(set) var telemetryBusy = false
    private(set) var lastPushedTelemetry: TelemetryResponse?
    /// Set by DeviceServices: every telemetry and status reply, for the
    /// telemetry history (TelemetryHistoryStore).
    var onTelemetryReply: @MainActor (TelemetryResponse, _ deviceProfileID: String) -> Void = { _, _ in }
    var onStatusReply: @MainActor (StatusResponse, _ deviceProfileID: String) -> Void = { _, _ in }
    private var attachedProfileID: String?
    private var telemetryPushPublicKey: Data?
    private var telemetryPushMinDeltas: Data?
    private var telemetryReattachTask: Task<Void, Never>?
    private var telemetryFailureTask: Task<Void, Never>?
    private var telemetryProfileID: String?
    private var didLoadTelemetryIntent = false

    private static let telemetryIntentEnabledSuffix = "telemetryPush.enabled"
    private static let telemetryIntentPublicKeySuffix = "telemetryPush.publicKey"
    private static let telemetryIntentMinDeltasSuffix = "telemetryPush.minDeltas"

    /// Every event this session emits, for the debug console. Bounded like
    /// the RX log.
    private(set) var eventLog: [String] = []

    weak var routeConnection: DeviceConnection?
    private var session: MeshCoreSession?
    private var eventsTask: Task<Void, Never>?
    private var eventLogStore: PersistentLogStore?
    private var didLoadPersistedLogs = false
    private var radioMonitoringTask: Task<Void, Never>?
    private var logFlushTask: Task<Void, Never>?
    private var pendingEventLines: [String] = []
    private var pendingRxLog: [ParsedRxLogData] = []

    func attach(session: MeshCoreSession, deviceProfileID: String) {
        clearLiveTelemetry()
        self.session = session
        attachedProfileID = deviceProfileID
        loadTelemetryIntentIfNeeded(for: deviceProfileID)
        if eventLogStore == nil {
            eventLogStore = PersistentLogStore(fileName: "\(MeshLogStorage.FileName.diagnosticsPrefix)\(deviceProfileID).log")
        }
        if !didLoadPersistedLogs {
            didLoadPersistedLogs = true
            let store = eventLogStore
            let lineLimit = Self.eventLogCapacity
            Task.detached { [weak self, store] in
                let lines = store?.loadLines(limit: lineLimit) ?? []
                guard !Task.isCancelled else { return }
                await self?.restorePersistedEventLog(lines)
            }
        }
        eventsTask?.cancel()
        eventsTask = Task { [weak self] in
            let stream = await session.events()
            for await event in stream {
                guard let self, !Task.isCancelled, self.session === session else { return }
                self.record(event)
            }
        }
        telemetryFailureTask?.cancel()
        telemetryFailureTask = Task { [weak self] in
            let failures = await session.telemetrySubscriptionFailures
            for await failure in failures {
                guard let self, !Task.isCancelled, self.session === session else { return }
                guard self.telemetryPushEnabled,
                      self.telemetryPushPublicKey?.prefix(6) == failure.publicKeyPrefix else { continue }
                self.telemetryPushNeedsAttention = true
                self.telemetryPushStatus = "Telemetry push renewal failed: \(failure.message). Reconnect or disable and re-enable push."
            }
        }
        scheduleTelemetryReattach(on: session)
    }

    func detach() {
        session = nil
        attachedProfileID = nil
        clearLiveTelemetry()
        // The next explicit connect must reload saved telemetry preferences.
        didLoadTelemetryIntent = false
        eventsTask?.cancel()
        eventsTask = nil
        flushPendingLogs()
        stopRadioMonitoring()
        telemetryReattachTask?.cancel()
        telemetryReattachTask = nil
        telemetryFailureTask?.cancel()
        telemetryFailureTask = nil
        telemetryPushEnabled = false
        telemetryPushStatus = nil
        telemetryPushNeedsAttention = false
        telemetryPushPublicKey = nil
        telemetryPushMinDeltas = nil
    }

    private func restorePersistedEventLog(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        // Events can arrive while the file is loading. Preserve those newer
        // in-memory entries and trim the combined history to the visible cap.
        eventLog = Array((lines + eventLog).suffix(Self.eventLogCapacity))
    }

    func record(_ event: MeshEvent) {
        if case let .telemetryResponse(response) = event, response.isPush,
           telemetryPushEnabled, telemetryPushPublicKey?.prefix(6) == response.publicKeyPrefix,
           Self.shouldDisplayPush(response, after: lastPushedTelemetry, now: .now) {
            lastPushedTelemetry = response
        }
        if let profileID = attachedProfileID {
            switch event {
            case let .telemetryResponse(response): onTelemetryReply(response, profileID)
            case let .statusResponse(status): onStatusReply(status, profileID)
            default: break
            }
        }
        let line = formattedLogLine(for: event)
        pendingEventLines.append(line)
        if case let .rxLogData(entry) = event {
            pendingRxLog.append(entry)
        }
        // A continuous burst can outrun the timer. Flush complete chunks
        // so counts, adverts and persistent log lines all survive.
        if pendingEventLines.count >= Self.eventLogCapacity {
            flushPendingLogs()
        } else {
            scheduleLogFlush()
        }
    }

    /// Meshes can generate a burst of packets in a few milliseconds. Batch
    /// observable-state and file updates so Diagnostics does not force a
    /// SwiftUI refresh and a file operation for every packet.
    private func scheduleLogFlush() {
        guard logFlushTask == nil else { return }
        logFlushTask = Task { [weak self] in
            try? await Task.sleep(for: Self.logFlushInterval)
            guard !Task.isCancelled else { return }
            self?.logFlushTask = nil
            self?.flushPendingLogs()
        }
    }

    private func flushPendingLogs() {
        logFlushTask?.cancel()
        logFlushTask = nil
        let lines = pendingEventLines
        let rxEntries = pendingRxLog
        pendingEventLines.removeAll(keepingCapacity: true)
        pendingRxLog.removeAll(keepingCapacity: true)

        guard !lines.isEmpty || !rxEntries.isEmpty else { return }
        eventLog.append(contentsOf: lines)
        if eventLog.count > Self.eventLogCapacity {
            eventLog.removeFirst(eventLog.count - Self.eventLogCapacity)
        }
        rxLog.append(contentsOf: rxEntries)
        if rxLog.count > Self.rxLogCapacity {
            rxLog.removeFirst(rxLog.count - Self.rxLogCapacity)
        }
        // Receive times for the Spectrum screen's packets-per-minute; the
        // RX log entries themselves carry no timestamp. Flush granularity
        // (250 ms) is plenty for a per-minute rate.
        let now = Date.now
        rxReceiveTimes.append(contentsOf: repeatElement(now, count: rxEntries.count))
        rxPacketCount += rxEntries.count
        // Appended in time order, so only a prefix can be stale; scanning
        // the whole array four times a second grew with traffic.
        if let firstFresh = rxReceiveTimes.firstIndex(where: { now.timeIntervalSince($0) <= Self.rxReceiveTimeWindow }) {
            if firstFresh > 0 { rxReceiveTimes.removeFirst(firstFresh) }
        } else {
            rxReceiveTimes.removeAll(keepingCapacity: true)
        }
        recentTraffic.append(contentsOf: rxEntries.map { LiveTraffic.Packet(receivedAt: now, data: $0) })
        // Adverts name the nodes that send them; keep those on the phone so
        // path hops can be named even when the companion's own contact
        // table doesn't have them (see HeardNodeDirectory).
        for entry in rxEntries where entry.payloadType == .advert {
            if let advert = AdvertRecord(payload: entry.packetPayload) {
                // Flood adverts carry the path they took; direct-routed ones
                // don't say how far they came.
                let isFlood = entry.routeType == .flood || entry.routeType == .tcFlood
                let hops = isFlood ? decodePathLen(entry.pathLength)?.hopCount : nil
                HeardNodeDirectory.shared.record(advert, hopCount: hops, at: now)
            }
        }
        recentTraffic.removeAll { now.timeIntervalSince($0.receivedAt) > LiveTraffic.retention }
        if recentTraffic.count > Self.recentTrafficCapacity {
            recentTraffic.removeFirst(recentTraffic.count - Self.recentTrafficCapacity)
        }
        eventLogStore?.append(lines: lines)
    }

    /// Clears the map's live traffic lines.
    func clearRecentTraffic() {
        mapClearedThrough = rxPacketCount + pendingRxLog.count
        recentTraffic.removeAll()
    }

    func clearEventLog() {
        logFlushTask?.cancel()
        logFlushTask = nil
        eventLog.removeAll()
        rxLog.removeAll()
        rxReceiveTimes.removeAll()
        recentTraffic.removeAll()
        pendingEventLines.removeAll()
        pendingRxLog.removeAll()
        mapClearedThrough = 0
    }

    /// A local quality estimate from the bounded RX buffer. It intentionally
    /// does not infer mesh-wide reachability, topology, or delivery success.
    var rxHealthSummary: RXHealthSummary? {
        let samples = rxLog.suffix(100)
        guard !samples.isEmpty else { return nil }

        let snrValues = samples.compactMap(\.snr)
        let rssiValues = samples.compactMap(\.rssi).map(Double.init)
        let snrScore = snrValues.isEmpty ? nil : normalizedScore(snrValues.reduce(0, +) / Double(snrValues.count), minimum: -20, maximum: 10)
        let rssiScore = rssiValues.isEmpty ? nil : normalizedScore(rssiValues.reduce(0, +) / Double(rssiValues.count), minimum: -130, maximum: -60)
        let score: Double
        switch (snrScore, rssiScore) {
        case let (snr?, rssi?): score = snr * 0.6 + rssi * 0.4
        case let (snr?, nil): score = snr
        case let (nil, rssi?): score = rssi
        case (nil, nil): score = 0
        }
        let repeatedReceptionCount = samples.count - Set(samples.map(\.packetHash)).count
        return RXHealthSummary(
            score: Int(score.rounded()),
            sampleCount: samples.count,
            averageSNR: snrValues.isEmpty ? nil : snrValues.reduce(0, +) / Double(snrValues.count),
            averageRSSI: rssiValues.isEmpty ? nil : rssiValues.reduce(0, +) / Double(rssiValues.count),
            repeatedReceptionCount: repeatedReceptionCount
        )
    }

    /// Groups only duplicate packets actually heard by this companion. A
    /// reception is not evidence of a named repeater or a complete mesh path;
    /// it is useful signal evidence when the same packet arrives more than
    /// once through the local radio.
    var repeatedPacketSummaries: [PacketReceptionSummary] {
        Dictionary(grouping: rxLog, by: \.packetHash)
            .compactMap { hash, entries in
                guard entries.count > 1 else { return nil }
                let snrs = entries.compactMap(\.snr)
                return PacketReceptionSummary(
                    packetHash: hash,
                    receptions: entries.count,
                    bestSNR: snrs.max(),
                    worstSNR: snrs.min()
                )
            }
            .sorted { $0.receptions > $1.receptions }
    }

    /// Compares the SNR reported at each trace position across recent
    /// traces of ONE path (the most recently traced contact and route).
    /// Hop N on a path to contact A and hop N on a path to contact B are
    /// usually different repeaters, so comparing them across contacts
    /// reported instability that wasn't there. Trace replies do not
    /// identify each intermediate node, so this reports signal variation by
    /// hop position rather than a confirmed route change. A hop needs at
    /// least `minimumSamplesPerHop` readings before it is flagged.
    var traceSignalTrend: TraceSignalTrend? {
        guard let latest = traceSignalHistory.last else { return nil }
        let samples = traceSignalHistory.filter { $0.pathKey == latest.pathKey }
        guard samples.count >= Self.minimumSamplesPerHop else { return nil }
        let maximumHopCount = samples.map { $0.hopSNRs.count }.max() ?? 0
        var weakHops: [TraceSignalTrend.HopFinding] = []
        var unstableHops: [TraceSignalTrend.HopFinding] = []
        for index in 0..<maximumHopCount {
            let values = samples.compactMap { $0.hopSNRs.indices.contains(index) ? $0.hopSNRs[index] : nil }
            guard values.count >= Self.minimumSamplesPerHop else { continue }
            let average = values.reduce(0, +) / Double(values.count)
            if average < -10 {
                weakHops.append(.init(hop: index + 1, sampleCount: values.count))
            }
            if let minimum = values.min(), let maximum = values.max(), maximum - minimum >= 8 {
                unstableHops.append(.init(hop: index + 1, sampleCount: values.count))
            }
        }
        return TraceSignalTrend(
            sampleCount: samples.count,
            contactName: latest.contactName,
            weakHops: weakHops,
            unstableHops: unstableHops
        )
    }

    static let minimumSamplesPerHop = 3

    /// Named, scored findings over the same evidence `traceSignalTrend`
    /// already computes — gives each weak/unstable hop position a
    /// category and remediation text instead of just a summary sentence.
    /// Deliberately NOT attempting an "impossible_hop" category (distance
    /// vs. expected LoRa range): that needs a trusted GPS fix for both
    /// ends, which this app has no concept of yet (a contact's advertised
    /// coordinate isn't verified, and the connected node's own fix isn't
    /// marked "confirmed" the way a dedicated location-trust feature would
    /// require) — scoring it anyway would risk a false "impossible" label
    /// off an untrusted position, exactly the overclaiming this file
    /// otherwise avoids.
    var namedAnomalies: [DiagnosticAnomaly] {
        guard let trend = traceSignalTrend else { return [] }
        var anomalies: [DiagnosticAnomaly] = []
        for finding in trend.weakHops {
            let hop = finding.hop
            anomalies.append(DiagnosticAnomaly(
                category: .weakLink,
                title: "Weak link at hop \(hop)",
                detail: "Average SNR at hop \(hop) on the path to \(trend.contactName) is below -10 dB across \(finding.sampleCount) traces.",
                remediation: "If this path matters, consider a repeater or a position change nearer that hop — a sustained low-SNR hop is the first one to drop packets under load."
            ))
        }
        for finding in trend.unstableHops {
            let hop = finding.hop
            anomalies.append(DiagnosticAnomaly(
                category: .pathInstability,
                title: "Variable signal at hop \(hop)",
                detail: "SNR at hop \(hop) on the path to \(trend.contactName) has swung by 8 dB or more across \(finding.sampleCount) traces — trace replies don't identify intermediate nodes by name, so this is reported as signal variation at that position, not a confirmed repeater change.",
                remediation: "Run a few more traces (Diagnostics > Trace, or Trace Average) before treating this hop as unreliable — a couple of outliers can look unstable on a short sample."
            ))
        }
        return anomalies
    }

    private func normalizedScore(_ value: Double, minimum: Double, maximum: Double) -> Double {
        min(100, max(0, (value - minimum) / (maximum - minimum) * 100))
    }

    private func formattedLogLine(for event: MeshEvent) -> String {
        let timestamp = Date().formatted(date: .omitted, time: .standard)
        if case let .rxLogData(entry) = event {
            let snr = entry.snr.map { String(describing: $0) } ?? "-"
            let rssi = entry.rssi.map { String(describing: $0) } ?? "-"
            return "\(timestamp) rx route=\(entry.routeType.displayName) payload=\(entry.payloadType.displayName) snr=\(snr) rssi=\(rssi) hash=\(entry.packetHash)"
        }
        if case let .connectionStateChanged(state) = event {
            // Spelled out so the log analyzer can count reconnects and
            // drops; the bare case name carried neither.
            let name: String = switch state {
            case .disconnected: "disconnected"
            case .connecting: "connecting"
            case .connected: "connected"
            case let .reconnecting(attempt): "reconnecting attempt=\(attempt)"
            case .failed: "failed"
            }
            return "\(timestamp) event=\(event.caseName) state=\(name)"
        }
        return "\(timestamp) event=\(event.caseName)"
    }

    /// Sensors with GPS (v1.19): push when moved this far (Diagnostics'
    /// Track Movement picker); 0 or unset = don't subscribe to position.
    static let movementMetersKey = "telemetryPushMovementMeters"
    private var telemetryPushMovementMeters: Double? {
        let meters = UserDefaults.standard.double(forKey: Self.movementMetersKey)
        return meters > 0 ? meters : nil
    }

    static func shouldDisplayPush(_ response: TelemetryResponse, after previous: TelemetryResponse?, now: Date) -> Bool {
        guard let date = response.timestamp, date <= now,
              now.timeIntervalSince(date) <= TelemetryHistoryStore.retention else { return false }
        return date >= (previous?.timestamp ?? .distantPast)
    }

    private func clearLiveTelemetry() {
        expiryTask?.cancel()
        expiryTask = nil
        telemetryExpiresAt = nil
        lastPushedTelemetry = nil
    }

    /// Consult the session's locally confirmed lease. This sends no radio requests.
    private func watchExpiry(_ subscription: TelemetrySubscription, session: MeshCoreSession, key: Data) {
        expiryTask?.cancel()
        telemetryExpiresAt = subscription.expiresAt
        expiryTask = Task { [weak self] in
            var deadline = subscription.expiresAt
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                catch { return }
                let latest = await session.telemetryExpiry(for: key)
                guard let self, !Task.isCancelled, self.session === session,
                      self.telemetryPushPublicKey == key else { return }
                guard let latest, latest > Date.now else {
                    self.lastPushedTelemetry = nil
                    self.telemetryPushNeedsAttention = true
                    self.telemetryPushStatus = "Push subscription expired. Disable and re-enable push to retry."
                    return
                }
                deadline = latest
                self.telemetryExpiresAt = latest
            }
        }
    }

    func enableTelemetryPush(for contact: PersistedContact) async {
        guard !telemetryBusy, !telemetryPushEnabled else { return }
        telemetryBusy = true
        defer { telemetryBusy = false }
        guard let session, let publicKey = Data(hexString: contact.publicKeyHex) else {
            telemetryPushStatus = "The selected contact has no valid public key."
            return
        }
        telemetryPushStatus = "Reading the sensor's current telemetry…"
        telemetryPushNeedsAttention = false
        do {
            let current = try await RouteObservation.query(routeConnection, session, contact) {
                try await session.requestTelemetry(from: publicKey, evidence: $0)
            }
            guard self.session === session else { return }
            let target: TelemetryPushDeltas.Target = contact.typeRawValue == ContactType.repeater.rawValue ? .repeater : .sensor
            let minDeltas = TelemetryPushDeltas.encode(current.dataPoints, target: target, movementMeters: telemetryPushMovementMeters)
            guard minDeltas.count >= 3 else {
                throw MeshCoreError.parseError("The sensor did not provide enough LPP fields to create a safe subscription.")
            }
            let subscription = try await session.subscribeTelemetry(from: publicKey, minDeltas: minDeltas)
            guard self.session === session else { return }
            clearLiveTelemetry()
            watchExpiry(subscription, session: session, key: publicKey)
            telemetryPushPublicKey = publicKey
            telemetryPushMinDeltas = minDeltas
            telemetryPushEnabled = true
            saveTelemetryIntent()
            telemetryPushNeedsAttention = false
            telemetryPushStatus = subscription.scopeName.map {
                "Subscribed; renewing before timeout (scope: \($0))."
            } ?? "Subscribed; renewing before timeout."
        } catch {
            guard self.session === session else { return }
            telemetryPushEnabled = false
            telemetryPushNeedsAttention = true
            telemetryPushStatus = "Telemetry push unavailable: \(error.localizedDescription)"
        }
    }

    func disableTelemetryPush() async {
        guard !telemetryBusy else { return }
        telemetryBusy = true
        defer { telemetryBusy = false }
        telemetryReattachTask?.cancel()
        telemetryReattachTask = nil
        let key = telemetryPushPublicKey
        clearLiveTelemetry()
        telemetryPushPublicKey = nil
        telemetryPushMinDeltas = nil
        telemetryPushEnabled = false
        removeTelemetryIntent()
        telemetryPushNeedsAttention = false
        telemetryPushStatus = "Telemetry push disabled."
        guard let session, let key else { return }
        do {
            try await session.unsubscribeTelemetry(from: key)
            guard self.session === session else { return }
            telemetryPushStatus = "Telemetry push unsubscribed."
        } catch {
            guard self.session === session else { return }
            telemetryPushNeedsAttention = true
            telemetryPushStatus = "Local push stopped. The sensor may still transmit until expiry. \(error.localizedDescription)"
        }
    }

    private func loadTelemetryIntentIfNeeded(for deviceProfileID: String) {
        guard !didLoadTelemetryIntent || telemetryProfileID != deviceProfileID else { return }
        telemetryPushEnabled = false
        telemetryPushPublicKey = nil
        telemetryPushMinDeltas = nil
        telemetryPushStatus = nil
        telemetryPushNeedsAttention = false
        didLoadTelemetryIntent = true
        telemetryProfileID = deviceProfileID
        let defaults = UserDefaults.standard
        let prefix = "\(deviceProfileID)."
        guard defaults.bool(forKey: prefix + Self.telemetryIntentEnabledSuffix),
              let publicKey = defaults.data(forKey: prefix + Self.telemetryIntentPublicKeySuffix),
              publicKey.count == 32,
              let minDeltas = defaults.data(forKey: prefix + Self.telemetryIntentMinDeltasSuffix),
              minDeltas.count >= 3 else {
            return
        }
        telemetryPushPublicKey = publicKey
        telemetryPushMinDeltas = minDeltas
        telemetryPushEnabled = true
        telemetryPushStatus = "Restoring telemetry push subscription…"
        telemetryPushNeedsAttention = false
    }

    private func saveTelemetryIntent() {
        guard let profileID = telemetryProfileID,
              let publicKey = telemetryPushPublicKey,
              let minDeltas = telemetryPushMinDeltas else { return }
        let prefix = "\(profileID)."
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: prefix + Self.telemetryIntentEnabledSuffix)
        defaults.set(publicKey, forKey: prefix + Self.telemetryIntentPublicKeySuffix)
        defaults.set(minDeltas, forKey: prefix + Self.telemetryIntentMinDeltasSuffix)
    }

    private func removeTelemetryIntent() {
        guard let profileID = telemetryProfileID else { return }
        let prefix = "\(profileID)."
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: prefix + Self.telemetryIntentEnabledSuffix)
        defaults.removeObject(forKey: prefix + Self.telemetryIntentPublicKeySuffix)
        defaults.removeObject(forKey: prefix + Self.telemetryIntentMinDeltasSuffix)
    }

    /// A MeshCore session is replaced on every reconnect. Keep the user's
    /// subscription intent in this per-device service and restore it once the
    /// replacement session reaches `.connected`; the firmware subscription
    /// itself is intentionally not treated as durable across transports.
    private func scheduleTelemetryReattach(on session: MeshCoreSession) {
        telemetryReattachTask?.cancel()
        guard telemetryPushEnabled,
              let publicKey = telemetryPushPublicKey,
              let minDeltas = telemetryPushMinDeltas else { return }

        telemetryPushStatus = "Waiting for the connection to restore telemetry push…"
        telemetryReattachTask = Task { [weak self] in
            let states = await session.connectionState
            for await state in states {
                guard !Task.isCancelled else { return }
                guard state == .connected else { continue }
                do {
                    let subscription = try await session.subscribeTelemetry(
                        from: publicKey,
                        minDeltas: minDeltas
                    )
                    guard let self, !Task.isCancelled else { return }
                    self.watchExpiry(subscription, session: session, key: publicKey)
                    self.telemetryPushEnabled = true
                    self.telemetryPushNeedsAttention = false
                    self.telemetryPushStatus = subscription.scopeName.map {
                        "Telemetry push restored; renewing before timeout (scope: \($0))."
                    } ?? "Telemetry push restored; renewing before timeout."
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.telemetryPushEnabled = false
                    self.telemetryPushNeedsAttention = true
                    self.telemetryPushStatus = "Telemetry push unavailable after reconnect: \(error.localizedDescription)"
                }
                return
            }
        }
    }

    /// Builds only from channel/type pairs the sensor actually returned.
    /// Zero values request the smallest representable delta without inventing
    /// a field the firmware did not provide.
    func refreshStats() async {
        guard let session else { return }
        async let core = try? session.getStatsCore()
        async let radio = try? session.getStatsRadio()
        async let packets = try? session.getStatsPackets()
        async let batt = try? session.getBattery()
        let snapshot = await (core, radio, packets, batt)
        guard !Task.isCancelled, self.session === session else { return }
        (coreStats, radioStats, packetStats, battery) = snapshot
        statsUpdatedAt = .now
        if let radioStats {
            radioHistory.append(RadioHistorySample(
                timestamp: .now,
                noiseFloor: Double(radioStats.noiseFloor),
                rssi: Double(radioStats.lastRSSI),
                snr: radioStats.lastSNR
            ))
            if radioHistory.count > Self.radioHistoryCapacity {
                radioHistory.removeFirst(radioHistory.count - Self.radioHistoryCapacity)
            }
        }
    }

    func startRadioMonitoring() {
        guard !isMonitoringRadio else { return }
        isMonitoringRadio = true
        radioMonitoringTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                // Paused while the app is in the background (it keeps
                // running there for Bluetooth); picks up again on return.
                if Self.isAppActive {
                    await self?.refreshStats()
                }
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    break
                }
            }
            // stopRadioMonitoring owns the flag. A replacement may already be running.
        }
    }

    private static var isAppActive: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .active
        #else
        true
        #endif
    }

    func stopRadioMonitoring() {
        radioMonitoringTask?.cancel()
        radioMonitoringTask = nil
        isMonitoringRadio = false
    }

    /// A ping test: single-hop path discovery to a contact, timing the
    /// round trip.
    func ping(_ contact: PersistedContact) async {
        guard let session, let key = Data(hexString: contact.publicKeyHex) else { return }
        let started = Date()
        do {
            // Subscribe before sending, and only accept a reply for THIS
            // contact. A late reply to an earlier ping (multi-hop discovery
            // can outlast the timeout) used to be accepted here and its
            // route saved onto whichever contact was pinged next.
            let stream = await session.events(filter: .eventType {
                if case let .pathResponse(info) = $0 { info.matches(publicKey: key) } else { false }
            })
            _ = try await session.sendPathDiscovery(to: key)
            let event = await Self.firstEvent(from: stream, timeout: 15)
            if case let .pathResponse(info) = event {
                let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
                lastPingResult = "Reply in \(elapsedMs) ms"
                // A successful path discovery is the ONLY way a contact
                // that's never had a direct route learned (isFloodPath —
                // the device simply has never synced one) can ever become
                // traceable: `tracePath` below requires a real, non-empty
                // hop path, which sendTrace's own firmware-level validation
                // demands (see its doc comment — a path-less trace frame is
                // rejected outright, so there's no flood-routed fallback to
                // use instead). Previously this response's actual outPath/
                // inPath bytes were discarded after just measuring round-
                // trip time, so a contact stayed permanently "no known
                // path" — and therefore permanently untraceable — even
                // after every subsequent successful ping. Persist it here
                // so Trace actually has something to work with afterward.
                if info.outPathLength != 0xFF, !info.outPath.isEmpty {
                    contact.outPathLength = info.outPathLength
                    contact.outPathHex = info.outPath.hexString
                    try? contact.modelContext?.save()
                }
            } else {
                lastPingResult = "No reply (timed out)"
            }
        } catch {
            lastPingResult = "Failed: \(error.userMessage)"
        }
    }

    /// Clears the last trace, which also removes its route from the map.
    func clearLastTrace() {
        lastTrace = nil
        lastTraceTargetKeyHex = nil
    }

    func tracePath(to contact: PersistedContact) async {
        guard let session else { return }
        guard !contact.isFloodPath else {
            lastError = "No known path to this contact yet — try Ping first to discover one."
            return
        }
        guard let path = Data(hexString: contact.outPathHex), !path.isEmpty else {
            // A real, valid 0-hop path (direct radio range, no
            // intermediate repeaters) decodes to zero path bytes — but the
            // device's own sendTrace firmware rejects a path-less trace
            // frame outright (there is nothing to record a hop at), so a
            // genuinely adjacent node can never be traced. This is a real
            // protocol limit, not a bug to route around — surface it
            // distinctly from the flood/unknown case above instead of the
            // same generic message either way.
            lastError = "This node is within direct range (0 hops) — there's nothing to trace."
            return
        }
        do {
            lastTrace = nil
            lastTraceTargetKeyHex = contact.publicKeyHex
            // Tag the trace and match on it, subscribing first, so a late
            // reply from an earlier attempt isn't credited to this one.
            let tag = UInt32.random(in: 1...UInt32.max)
            let stream = await session.events(filter: .eventType {
                if case let .traceData(info) = $0 { info.tag == tag } else { false }
            })
            _ = try await session.sendTrace(tag: tag, authCode: nil, flags: 0, path: path)
            let event = await Self.firstEvent(from: stream, timeout: 20)
            if case let .traceData(info) = event {
                lastTrace = info
                traceSignalHistory.append(TraceSignalObservation(
                    timestamp: .now,
                    pathKey: "\(contact.publicKeyHex)|\(contact.outPathHex)",
                    contactName: contact.advertisedName,
                    hopSNRs: info.path.map(\.snr)
                ))
                if traceSignalHistory.count > Self.traceHistoryCapacity {
                    traceSignalHistory.removeFirst(traceSignalHistory.count - Self.traceHistoryCapacity)
                }
                // Persisted on the contact itself (not just this service's
                // in-memory traceSignalHistory above) so its
                // own detail view can show a per-hop sparkline that
                // survives an app restart — see PersistedContact's own doc
                // comment on lastTraceHopSNRsCSV.
                contact.lastTraceHopSNRsCSV = info.path.map { String($0.snr) }.joined(separator: ",")
                contact.lastTraceAt = .now
                try? contact.modelContext?.save()
                lastError = nil
            } else {
                lastError = "Trace timed out."
            }
        } catch {
            lastError = error.userSentence
        }
    }

    /// Adds a node found by discovery to the companion's own contact table,
    /// so DMs and admin actions to it work. Callers mirror it locally only
    /// after this succeeds.
    func addDiscoveredContact(publicKey: Data, nodeType: UInt8, name: String) async throws {
        guard let session else { throw MeshCoreError.invalidInput("Not connected.") }
        try await session.updateContact(
            publicKey: publicKey,
            type: ContactType(rawValue: nodeType) ?? .chat,
            flags: ContactFlags(rawValue: 0),
            outPathLength: 0xFF,
            outPath: Data(),
            advertisedName: name,
            lastAdvertisement: .now,
            latitude: 0,
            longitude: 0
        )
    }

    /// First event from an already-subscribed stream, or nil after
    /// `timeout`. Subscribing before the send closes the window where a
    /// fast reply arrives before anyone is listening.
    private static func firstEvent(from stream: AsyncStream<MeshEvent>, timeout: TimeInterval) async -> MeshEvent? {
        await withTaskGroup(of: MeshEvent?.self) { group in
            group.addTask {
                for await event in stream { return event }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Runs several ordinary protocol traces and averages each returned hop's
    /// SNR. The mesh does not expose a separate batch-trace operation, so
    /// this deliberately reports both requested and completed attempts.
    func tracePathAverage(to contact: PersistedContact, attempts: Int = 3) async {
        guard attempts > 0 else { return }
        var traces: [TraceInfo] = []
        for attempt in 1...attempts {
            await tracePath(to: contact)
            if let lastTrace { traces.append(lastTrace) }
            // No known path, or a real but path-less (0-hop) route, can't
            // change between attempts a second apart — both are static
            // facts about this contact, not a transient network condition
            // worth retrying. Only an actual timeout on a genuine
            // multi-hop path is worth trying again.
            let hasRetryableTracePath = !contact.isFloodPath && !contact.outPathHex.isEmpty
            guard hasRetryableTracePath else { break }
            if attempt < attempts { try? await Task.sleep(for: .seconds(1)) }
        }
        let samplesByHop = traces.reduce(into: [Int: [Double]]()) { values, trace in
            for (index, hop) in trace.path.enumerated() {
                values[index, default: []].append(hop.snr)
            }
        }
        lastTraceAverage = TraceAverage(
            requestedAttempts: attempts,
            completedAttempts: traces.count,
            hopSNRAverages: samplesByHop.keys.sorted().map { hop in
                let values = samplesByHop[hop] ?? []
                return values.reduce(0, +) / Double(values.count)
            }
        )
    }

    /// Scans for nearby nodes for `window` seconds, collecting every
    /// `discoverResponse` event from this request. The filter is a node-type
    /// bitmask evaluated by the responder — `0` matches no type at all (this
    /// used to be the default, which made every scan structurally empty).
    func discoverNodes(filter: UInt8 = NodeDiscoveryFilter.allNodeTypes, window: TimeInterval = 8) async {
        guard !isDiscovering else { return }
        guard let session else {
            lastError = "Connect a companion node before scanning for nearby nodes."
            return
        }
        isDiscovering = true
        defer { isDiscovering = false }
        discoveredNodes = []
        do {
            // Subscribe before the broadcast. A nearby node can reply before
            // sendNodeDiscoverRequest returns, which previously made those
            // fast replies disappear. Tag matching also excludes unrelated
            // discovery traffic from another client on the same mesh.
            let requestTag = UInt32.random(in: 1...UInt32.max)
            let requestTagData = withUnsafeBytes(of: requestTag.littleEndian) { Data($0) }
            // Every layer of this pipeline is byte-for-byte verified against
            // meshcore_py, so when a scan comes back empty the question is
            // *which side* went silent. Watch all control-plane traffic
            // during the window and label the outcome, instead of a strict
            // tag-only filter that made every failure mode look identical.
            // Responses are accepted regardless of tag: on a real mesh a
            // colliding concurrent scan from another client is far rarer
            // than the failure modes the strict filter was hiding.
            let stream = await session.events(filter: .eventType {
                switch $0 {
                case .discoverResponse, .controlData, .parseFailure: return true
                default: return false
                }
            })
            var otherControlFrames = 0
            var undecodedFrames = 0
            var foreignTagResponses = 0
            let collectTask = Task { [weak self] in
                for await event in stream {
                    guard let self, !Task.isCancelled, self.session === session else { return }
                    switch event {
                    case let .discoverResponse(response):
                        if response.tag != requestTagData { foreignTagResponses += 1 }
                        self.mergeDiscoverResponse(response)
                    case .controlData:
                        otherControlFrames += 1
                    case .parseFailure:
                        undecodedFrames += 1
                    default:
                        break
                    }
                }
            }
            defer { collectTask.cancel() }
            guard !Task.isCancelled, self.session === session else { return }
            // Prefer complete keys so an answer can be saved as a real
            // addressable contact. Older/low-bandwidth responders may still
            // return a prefix; the UI keeps those visible but read-only.
            _ = try await session.sendNodeDiscoverRequest(
                filter: filter,
                prefixOnly: false,
                tag: requestTag
            )
            try await Task.sleep(for: .seconds(window / 2))
            guard self.session === session else { return }
            // Compatibility fallback: reference clients (meshcore_py,
            // meshcore-cli) only ever send the prefix-only form, so that is
            // the request shape deployed responder firmware is proven to
            // answer. Re-ask with the same tag so either response style
            // lands in this scan; mergeDiscoverResponse collapses a prefix
            // answer into its full-key sibling.
            _ = try? await session.sendNodeDiscoverRequest(
                filter: filter,
                prefixOnly: true,
                tag: requestTag
            )
            try await Task.sleep(for: .seconds(window / 2))
            guard self.session === session else { return }
            lastError = nil
            if discoveredNodes.isEmpty {
                // Label which layer went silent so an empty scan is
                // actionable instead of a mystery.
                if undecodedFrames > 0 {
                    lastError = "\(undecodedFrames) frame(s) arrived during the scan but could not be decoded — export the Debug Console log and report it."
                } else if otherControlFrames > 0 {
                    lastError = "\(otherControlFrames) control frame(s) arrived but none were discovery responses. The responding firmware may use a newer control format."
                } else {
                    lastError = "No nodes answered. On current firmware only repeaters and sensor nodes reply to discovery — companions never do (they announce themselves via advertisements instead) — and discovery is zero-hop, so a responder must be in direct radio range."
                }
            } else if foreignTagResponses > 0 {
                lastError = "Note: \(foreignTagResponses) response(s) carried a different request tag (another client may be scanning too); they are included above."
            }
        } catch {
            guard !Task.isCancelled, self.session === session else { return }
            lastError = error.userSentence
        }
    }

    /// Deduplicates scan answers: a node can answer more than once during a
    /// scan (and, with the compatibility fallback, in both full-key and
    /// prefix-only shapes). A full key absorbs its own 8-byte prefix; among
    /// same-shape duplicates the clearest observed response wins.
    private func mergeDiscoverResponse(_ response: DiscoverResponse) {
        if let index = discoveredNodes.firstIndex(where: { existing in
            existing.publicKey == response.publicKey
                || existing.publicKey.starts(with: response.publicKey)
                || response.publicKey.starts(with: existing.publicKey)
        }) {
            let existing = discoveredNodes[index]
            // A full key always replaces its prefix; otherwise keep the
            // stronger signal.
            if response.publicKey.count > existing.publicKey.count
                || (response.publicKey.count == existing.publicKey.count && response.snr > existing.snr) {
                discoveredNodes[index] = response
            }
        } else {
            discoveredNodes.append(response)
        }
    }

    func exportLogText() -> String {
        flushPendingLogs()
        var lines = ["SwiftMesh diagnostics export — \(Date().formatted())", ""]
        lines.append("-- RX log (\(rxLog.count) entries) --")
        for entry in rxLog {
            let snr = entry.snr.map { String(describing: $0) } ?? "-"
            let rssi = entry.rssi.map { String(describing: $0) } ?? "-"
            lines.append("\(entry.routeType.displayName) \(entry.payloadType.displayName) snr=\(snr) rssi=\(rssi) hash=\(entry.packetHash)")
        }
        lines.append("")
        lines.append("-- Event log (\(eventLog.count) entries) --")
        lines.append(contentsOf: eventLog)
        lines.append("")
        // The event log above only captures MeshEvents dispatched by the
        // CURRENT session — it goes completely silent for exactly the span
        // a BLE link is actually down, which is precisely the window a
        // background-disconnect report needs. Confirmed live: a tester's
        // "Report a Problem" export had a 67-minute gap with nothing in
        // the event log at all and no way to tell whether the link
        // actually dropped or the app just stopped polling.
        // `SystemLogExport` pulls `DeviceConnection`'s state transitions
        // and `BLECentral`'s raw connect/disconnect/restore events back
        // out of unified logging to fill that gap.
        lines.append("-- System/BLE log --")
        lines.append(SystemLogExport.text())
        return lines.joined(separator: "\n")
    }

    /// Exports structured RX records for spreadsheet or mapping analysis.
    /// The companion does not supply a per-record timestamp, so this output
    /// intentionally preserves capture order rather than fabricating one.
    func exportRXLogCSV() -> String {
        flushPendingLogs()
        let header = "capture_order,route_type,payload_type,payload_version,snr_db,rssi_dbm,path_length,path_nodes_hex,packet_hash,sender_hash,recipient_hash,transport_code_hex,raw_packet_hex"
        var rows = [header]
        for (offset, entry) in rxLog.enumerated() {
            rows.append(csvRow(captureOrder: offset + 1, entry: entry))
        }
        return rows.joined(separator: "\n")
    }

    private func csvRow(captureOrder: Int, entry: ParsedRxLogData) -> String {
        let pathNodes = entry.pathNodes.map { String(format: "%02x", $0) }.joined()
        let fields: [String] = [
            String(captureOrder),
            entry.routeType.displayName,
            entry.payloadType.displayName,
            String(entry.payloadVersion),
            entry.snr.map { String($0) } ?? "",
            entry.rssi.map { String($0) } ?? "",
            String(entry.pathLength),
            pathNodes,
            entry.packetHash,
            entry.senderPubkeyPrefix?.hexString ?? "",
            entry.recipientPubkeyPrefix?.hexString ?? "",
            entry.transportCode?.hexString ?? "",
            entry.rawPayload.hexString
        ]
        return fields.map(csvField).joined(separator: ",")
    }

    private func csvField(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }
}

struct RadioHistorySample: Identifiable {
    let timestamp: Date
    let noiseFloor: Double
    let rssi: Double
    let snr: Double
    var id: Date { timestamp }
}

struct TraceAverage {
    let requestedAttempts: Int
    let completedAttempts: Int
    let hopSNRAverages: [Double]
}

struct TraceSignalObservation: Identifiable {
    let timestamp: Date
    /// Contact key plus route; trends compare only samples with one key.
    let pathKey: String
    let contactName: String
    let hopSNRs: [Double]
    var id: Date { timestamp }
}

struct TraceSignalTrend {
    struct HopFinding: Equatable {
        let hop: Int
        let sampleCount: Int
    }

    let sampleCount: Int
    let contactName: String
    let weakHops: [HopFinding]
    let unstableHops: [HopFinding]

    var weakHopIndices: [Int] { weakHops.map(\.hop) }
    var unstableHopIndices: [Int] { unstableHops.map(\.hop) }

    var summary: String {
        var parts: [String] = []
        if !weakHopIndices.isEmpty {
            parts.append("weak average SNR at hop \(hopList(weakHopIndices))")
        }
        if !unstableHopIndices.isEmpty {
            parts.append("variable SNR at hop \(hopList(unstableHopIndices))")
        }
        return parts.isEmpty
            ? "No weak or variable trace positions observed."
            : parts.joined(separator: "; ") + "."
    }

    private func hopList(_ values: [Int]) -> String {
        values.map(String.init).joined(separator: ", ")
    }
}

/// A named, categorized finding derived from `traceSignalTrend`'s raw
/// weak/unstable hop positions — mirrors the named-anomaly convention
/// several other MeshCore clients use (hop_goblin, weak_link,
/// route_flapping), scoped to only what this app can actually evidence
/// from a connected companion's own trace replies.
struct DiagnosticAnomaly: Identifiable {
    enum Category: String {
        case weakLink = "weak_link"
        case pathInstability = "path_instability"

        var displayName: String {
            switch self {
            case .weakLink: "Weak Link"
            case .pathInstability: "Path Instability"
            }
        }

        var systemImage: String {
            switch self {
            case .weakLink: "wifi.exclamationmark"
            case .pathInstability: "waveform.path.ecg"
            }
        }
    }

    var id: String { "\(category.rawValue):\(title)" }
    let category: Category
    let title: String
    let detail: String
    let remediation: String
}

struct PacketReceptionSummary: Identifiable {
    let packetHash: String
    let receptions: Int
    let bestSNR: Double?
    let worstSNR: Double?
    var id: String { packetHash }

    var snrRangeDescription: String {
        guard let bestSNR, let worstSNR else { return "SNR unavailable" }
        return String(format: "%.1f to %.1f dB", worstSNR, bestSNR)
    }
}
