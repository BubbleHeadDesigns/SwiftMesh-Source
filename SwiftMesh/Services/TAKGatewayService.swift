//
//  TAKGatewayService.swift
//  SwiftMesh
//
//  Optional, opt-in gateway that relays real (non-drill) MAYDAY/URGENT MECP
//  incidents, and optionally this device's own position plus its mesh
//  contacts' last-known positions, to ATAK/WinTAK or a TAK Server as
//  Cursor-on-Target events (see CoTEvent, TAKTransport). Either or both
//  transports can be enabled (UDP broadcast/multicast on the local network,
//  and/or a configured TAK Server), the user's choice.
//
//  Position relay is a separate opt-in from the gateway itself
//  (`TAKGatewaySettingsStore.relayPositions`): continuously broadcasting
//  every mesh contact's location to a TAK network is a materially bigger
//  exposure decision than relaying an emergency report someone explicitly
//  sent, so turning on the gateway for MECP alerts doesn't silently start
//  streaming everyone's position too.
//
//  Mirrors MQTTBridgeService's shape (a periodic tick, a weak `shared`
//  reference read directly rather than injected via `.environment(_:)`; see
//  that file's header comment for why). The tick runs whenever the gateway
//  is on: it re-sends every still-open emergency (a CoT alert goes stale
//  after 10 minutes, and an incident can stay open far longer) and, only if
//  position relay is enabled, the position reports.
//

import Foundation
import SwiftData
import Observation
import CryptoKit

@MainActor
@Observable
final class TAKGatewayService {
    private static weak var activeInstance: TAKGatewayService?
    static var shared: TAKGatewayService? { activeInstance }

    /// Contacts whose last advertisement is older than this aren't relayed
    /// at all, and a relayed position goes stale this long after it was
    /// heard, so TAK never shows a months-old fix as a live unit.
    static let maxPositionAge: TimeInterval = 24 * 60 * 60

    private let hub: DeviceHub
    private let modelContext: ModelContext
    private let udpSender = TAKUDPSender()
    private let serverConnection = TAKServerConnection()
    private var loopTask: Task<Void, Never>?
    /// Every send goes through this chain, one at a time, so a MECP alert
    /// fired mid-tick can't race the tick into opening a second TAK Server
    /// connection, and `lastError` reflects sends in the order they ran.
    private var settingsGeneration = 0
    private var sendChain: Task<Void, Never>?
    private var skipServerForRestOfTick = false

    private(set) var lastError: String?

    init(hub: DeviceHub, modelContext: ModelContext) {
        self.hub = hub
        self.modelContext = modelContext
        Self.activeInstance = self
    }

    private var isActive: Bool {
        TAKGatewaySettingsStore.isEnabled
            && (TAKGatewaySettingsStore.udpEnabled || TAKGatewaySettingsStore.takServerEnabled)
    }

    /// Call once at launch and again whenever gateway settings change.
    func applySettingsChanged() {
        settingsGeneration += 1
        lastError = nil
        loopTask?.cancel()
        loopTask = nil
        if !isActive || !TAKGatewaySettingsStore.takServerEnabled {
            Task { [serverConnection] in await serverConnection.disconnect() }
        }
        guard isActive else { return }
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    /// Open incidents are re-sent only while they're recent. An incident
    /// nobody resolved (or one restored from a backup) used to raise a live
    /// 911 on the TAK network every 30 seconds, forever.
    static let alertResendWindow: TimeInterval = 2 * 60 * 60

    private func tick() async {
        for incident in openEmergencyIncidents() {
            guard !Task.isCancelled else { return }
            guard !incident.isResolved,
                  let xml = Self.incidentXML(for: incident, in: modelContext) else { continue }
            await enqueue(xml).value
        }
        guard TAKGatewaySettingsStore.relayPositions else { return }
        // One unreachable-server timeout per tick is enough: once the TAK
        // Server leg fails, the rest of this tick's position reports go out
        // over UDP only, so a fresh MECP alert isn't stuck behind a queue of
        // position reports each waiting out its own connect timeout.
        skipServerForRestOfTick = false
        defer { skipServerForRestOfTick = false }

        let callsign = TAKGatewaySettingsStore.ownCallsign
        for connection in hub.connections {
            guard !Task.isCancelled else { return }
            guard connection.state == .connected, let selfInfo = connection.selfInfo,
                  Self.validPoint(selfInfo.latitude, selfInfo.longitude) else { continue }
            let xml = CoTEvent.positionReport(
                uid: "SwiftMesh-\(selfInfo.publicKey.hexString)",
                callsign: "\(callsign) (\(selfInfo.name))",
                latitude: selfInfo.latitude,
                longitude: selfInfo.longitude
            )
            await enqueue(xml, isPositionReport: true).value
        }

        let now = Date.now
        let cutoff = now.addingTimeInterval(-Self.maxPositionAge)
        for profileID in Set(hub.connections.map(\.profileID)) {
            let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate<PersistedContact> {
                $0.deviceProfileID == profileID && $0.isBlocked == false && $0.lastModified >= cutoff
            })
            guard let contacts = try? modelContext.fetch(descriptor) else { continue }
            for contact in contacts where contact.hasLocation {
                guard !Task.isCancelled else { return }
                guard let heard = Self.positionTime(for: contact, now: .now) else { continue }
                let xml = CoTEvent.positionReport(
                    uid: "SwiftMesh-\(contact.publicKeyHex)",
                    callsign: contact.advertisedName,
                    latitude: contact.latitude,
                    longitude: contact.longitude,
                    lastHeard: heard,
                    staleAt: heard.addingTimeInterval(Self.maxPositionAge)
                )
                await enqueue(xml, isPositionReport: true).value
            }
        }
    }

    // MARK: - MECP

    /// Pushed by MessagingCenter the moment a real (non-drill) MAYDAY/URGENT
    /// MECP report is tracked, rather than waiting for the next tick: an
    /// emergency alert reaching TAK late defeats the point.
    func relayMECPAlert(_ incident: MECPIncident) {
        guard isActive, !incident.isResolved,
              let xml = Self.incidentXML(for: incident, in: modelContext) else { return }
        enqueue(xml)
    }

    /// Pushed by IncidentView when the user taps Resolve.
    func relayMECPResolved(_ incident: MECPIncident) {
        guard isActive, incident.isResolved,
              let xml = Self.incidentXML(for: incident, in: modelContext) else { return }
        enqueue(xml)
    }

    private func openEmergencyIncidents() -> [MECPIncident] {
        let recent = Date.now.addingTimeInterval(-Self.alertResendWindow)
        let descriptor = FetchDescriptor<MECPIncident>(predicate: #Predicate<MECPIncident> {
            $0.isResolved == false && $0.severityRawValue <= 1 && $0.lastHeardAt >= recent
        })
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    static func incidentXML(for incident: MECPIncident, in modelContext: ModelContext) -> String? {
        guard incident.severity.bypassesMute, !incident.isDrill,
              !incident.codes.contains(where: MECPCode.isResponse) else { return nil }
        let position = uniquePosition(for: incident, in: modelContext)
        if incident.isResolved {
            return CoTEvent.emergencyCancel(
                uid: alertUID(for: incident),
                callsign: incident.senderDisplayName,
                latitude: position?.latitude,
                longitude: position?.longitude
            )
        }
        return CoTEvent.emergencyAlert(
            uid: Self.alertUID(for: incident),
            callsign: incident.senderDisplayName,
            severityLabel: incident.severity.label,
            codesText: incident.codesText,
            freetext: incident.freetext,
            latitude: position?.latitude,
            longitude: position?.longitude,
            firstHeard: incident.firstHeardAt
        )
    }

    /// The incident ID embeds SwiftMesh's device profile ID, which can be a
    /// LAN address (`wifi:192.168.1.5:5000`) or a local Bluetooth
    /// identifier. A truncated hash keeps the uid stable per incident
    /// without broadcasting those identifiers to everyone on the TAK network.
    private static func alertUID(for incident: MECPIncident) -> String {
        let digest = SHA256.hash(data: Data(incident.id.utf8))
        return "SwiftMesh-mecp-" + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private static func validPoint(_ latitude: Double, _ longitude: Double) -> Bool {
        (-90...90).contains(latitude) && (-180...180).contains(longitude) &&
            (latitude != 0 || longitude != 0)
    }

    /// Apply the same clock and privacy checks to periodic markers, alerts and cancels.
    static func positionTime(for contact: PersistedContact, now: Date) -> Date? {
        guard !contact.isBlocked, validPoint(contact.latitude, contact.longitude) else { return nil }
        // A fast remote clock cannot extend the life of an older local observation.
        let heard = min(contact.lastAdvertisement, contact.lastModified)
        guard heard <= now, now.timeIntervalSince(heard) < maxPositionAge else { return nil }
        return heard
    }

    /// The sender's last-known position, only when `senderKey` identifies
    /// exactly one contact. Channel and room reports often carry only a
    /// short key prefix, which can match several nodes; attaching the first
    /// match's location to a 911 alert would send responders to the wrong
    /// place, so an ambiguous prefix is treated as an unknown position.
    private static func uniquePosition(for incident: MECPIncident, in modelContext: ModelContext) -> (latitude: Double, longitude: Double)? {
        let key = incident.senderKey.lowercased()
        guard !key.isEmpty, key.allSatisfy(\.isHexDigit) else { return nil }
        let profileID = incident.deviceProfileID
        let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate<PersistedContact> {
            $0.deviceProfileID == profileID
        })
        let matches = ((try? modelContext.fetch(descriptor)) ?? []).filter { $0.publicKeyHex.lowercased().hasPrefix(key) }
        guard matches.count == 1, let contact = matches.first, Self.positionTime(for: contact, now: .now) != nil else { return nil }
        return (contact.latitude, contact.longitude)
    }

    // MARK: - Delivery

    @discardableResult
    private func enqueue(_ xml: String, isPositionReport: Bool = false) -> Task<Void, Never> {
        let generation = settingsGeneration
        let previous = sendChain
        let task = Task { [weak self] in
            await previous?.value
            await self?.deliver(xml, isPositionReport: isPositionReport, generation: generation)
        }
        sendChain = task
        return task
    }

    private func deliver(_ xml: String, isPositionReport: Bool, generation: Int) async {
        // Re-checked at delivery time: a send queued just before the user
        // turned the gateway off used to still go out, and reopen the TAK
        // Server connection after applySettingsChanged() had closed it.
        guard generation == settingsGeneration, isActive,
              !isPositionReport || TAKGatewaySettingsStore.relayPositions else { return }
        var errors: [String] = []
        if TAKGatewaySettingsStore.udpEnabled && !TAKGatewaySettingsStore.validHost(TAKGatewaySettingsStore.udpHost) {
            errors.append("Invalid UDP host")
        } else if TAKGatewaySettingsStore.udpEnabled {
            do {
                try await udpSender.send(xml, host: TAKGatewaySettingsStore.udpHost, port: UInt16(clamping: TAKGatewaySettingsStore.udpPort))
            } catch {
                errors.append("UDP: \(error.userMessage)")
            }
        }
        guard generation == settingsGeneration, isActive else { return }
        if TAKGatewaySettingsStore.takServerEnabled && !TAKGatewaySettingsStore.validHost(TAKGatewaySettingsStore.takServerHost) {
            errors.append("Invalid TAK Server host")
        } else if TAKGatewaySettingsStore.takServerEnabled,
           !(isPositionReport && skipServerForRestOfTick) {
            do {
                try await serverConnection.send(
                    xml,
                    host: TAKGatewaySettingsStore.takServerHost,
                    port: UInt16(clamping: TAKGatewaySettingsStore.takServerPort),
                    useTLS: TAKGatewaySettingsStore.takServerUseTLS
                )
            } catch {
                if isPositionReport { skipServerForRestOfTick = true }
                errors.append("TAK Server: \(error.userMessage)")
            }
        }
        guard generation == settingsGeneration else { return }
        lastError = errors.isEmpty ? nil : errors.joined(separator: "; ")
    }
}
