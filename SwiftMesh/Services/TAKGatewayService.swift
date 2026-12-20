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
        loopTask?.cancel()
        loopTask = nil
        guard isActive else {
            lastError = nil
            Task { [serverConnection] in await serverConnection.disconnect() }
            return
        }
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
            await enqueue(alertXML(for: incident)).value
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
            guard let selfInfo = connection.selfInfo, selfInfo.latitude != 0 || selfInfo.longitude != 0 else { continue }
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
                // `lastAdvertisement` is the remote node's own clock. A node
                // with a future clock (common on boards with no RTC, or
                // deliberate) would otherwise be relayed indefinitely as a
                // live unit, so it's bounded by when the companion recorded
                // the contact and by now.
                let heard = min(contact.lastAdvertisement, contact.lastModified, now)
                guard heard >= cutoff else { continue }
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
        guard isActive, Self.isRelayable(incident) else { return }
        enqueue(alertXML(for: incident))
    }

    /// Pushed by IncidentView when the user taps Resolve.
    func relayMECPResolved(_ incident: MECPIncident) {
        guard isActive, Self.isRelayable(incident) else { return }
        let position = uniquePosition(for: incident)
        enqueue(CoTEvent.emergencyCancel(
            uid: Self.alertUID(for: incident),
            callsign: incident.senderDisplayName,
            latitude: position?.latitude,
            longitude: position?.longitude
        ))
    }

    private static func isRelayable(_ incident: MECPIncident) -> Bool {
        incident.severity.bypassesMute && !incident.isDrill
    }

    private func openEmergencyIncidents() -> [MECPIncident] {
        let recent = Date.now.addingTimeInterval(-Self.alertResendWindow)
        let descriptor = FetchDescriptor<MECPIncident>(predicate: #Predicate<MECPIncident> {
            $0.isResolved == false && $0.severityRawValue <= 1 && $0.lastHeardAt >= recent
        })
        return ((try? modelContext.fetch(descriptor)) ?? []).filter(Self.isRelayable)
    }

    private func alertXML(for incident: MECPIncident) -> String {
        let position = uniquePosition(for: incident)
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

    /// The sender's last-known position, only when `senderKey` identifies
    /// exactly one contact. Channel and room reports often carry only a
    /// short key prefix, which can match several nodes; attaching the first
    /// match's location to a 911 alert would send responders to the wrong
    /// place, so an ambiguous prefix is treated as an unknown position.
    private func uniquePosition(for incident: MECPIncident) -> (latitude: Double, longitude: Double)? {
        let key = incident.senderKey.lowercased()
        guard !key.isEmpty, key.allSatisfy(\.isHexDigit) else { return nil }
        let profileID = incident.deviceProfileID
        let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate<PersistedContact> {
            $0.deviceProfileID == profileID
        })
        let matches = ((try? modelContext.fetch(descriptor)) ?? []).filter { $0.publicKeyHex.lowercased().hasPrefix(key) }
        guard matches.count == 1, let contact = matches.first, contact.hasLocation else { return nil }
        return (contact.latitude, contact.longitude)
    }

    // MARK: - Delivery

    @discardableResult
    private func enqueue(_ xml: String, isPositionReport: Bool = false) -> Task<Void, Never> {
        let previous = sendChain
        let task = Task { [weak self] in
            await previous?.value
            await self?.deliver(xml, isPositionReport: isPositionReport)
        }
        sendChain = task
        return task
    }

    private func deliver(_ xml: String, isPositionReport: Bool) async {
        // Re-checked at delivery time: a send queued just before the user
        // turned the gateway off used to still go out, and reopen the TAK
        // Server connection after applySettingsChanged() had closed it.
        guard isActive else { return }
        var errors: [String] = []
        if TAKGatewaySettingsStore.udpEnabled {
            do {
                try await udpSender.send(xml, host: TAKGatewaySettingsStore.udpHost, port: UInt16(clamping: TAKGatewaySettingsStore.udpPort))
            } catch {
                errors.append("UDP: \(error.userMessage)")
            }
        }
        if TAKGatewaySettingsStore.takServerEnabled, !TAKGatewaySettingsStore.takServerHost.isEmpty,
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
        lastError = errors.isEmpty ? nil : errors.joined(separator: "; ")
    }
}
