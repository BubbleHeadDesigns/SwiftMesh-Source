//
//  DeviceServices.swift
//  SwiftMesh
//
//  The bundle of per-device services (messaging, contacts, repeater admin,
//  node config, diagnostics), created once per `DeviceConnection` and
//  re-attached to each new `MeshCoreSession` the connection builds.
//

import Foundation
import MeshCore
import SwiftData

@MainActor
final class DeviceServices {
    let messaging: MessagingCenter
    let contacts: ContactSyncService
    let channels: ChannelSyncService
    let repeaterAdmin = RepeaterAdminService()
    let nodeConfig = NodeConfigService()
    let diagnostics = DiagnosticsService()
    let pendingContacts = PendingContactsService()
    let localNodeCLI = LocalNodeCLIService()
    let remoteCLI = RemoteCompanionCLIService()
    let wardrive: WardriveService
    let telemetryHistory: TelemetryHistoryStore

    init(modelContext: ModelContext, onStatusSurfaceNeedsUpdate: @escaping @MainActor () -> Void = {}) {
        wardrive = WardriveService(diagnostics: diagnostics)
        messaging = MessagingCenter(modelContext: modelContext, onStatusSurfaceNeedsUpdate: onStatusSurfaceNeedsUpdate)
        contacts = ContactSyncService(modelContext: modelContext)
        channels = ChannelSyncService(modelContext: modelContext)
        telemetryHistory = TelemetryHistoryStore(modelContext: modelContext)
        diagnostics.onTelemetryReply = { [telemetryHistory] response, profileID in
            telemetryHistory.record(response, deviceProfileID: profileID)
        }
        diagnostics.onStatusReply = { [telemetryHistory] status, profileID in
            telemetryHistory.record(status, deviceProfileID: profileID)
        }
        repeaterAdmin.roomSyncSince = { [weak messaging] key in
            messaging?.roomSyncSince(forRoomPublicKey: key) ?? 0
        }
        messaging.shouldSuppressAdminResponse = { [repeaterAdmin, remoteCLI] senderPrefix, textType in
            repeaterAdmin.handlesAdminResponse(from: senderPrefix)
                || remoteCLI.handlesReply(from: senderPrefix, textType: textType)
        }
        // The message drain and the contact mirror run concurrently on every
        // connect; when a direct message from a not-yet-mirrored sender wins
        // that race it lands in a prefix-keyed thread. Fold those into the
        // real contact's thread as soon as the mirror catches up.
        contacts.onMirrorUpdated = { [messaging] in
            messaging.rekeyPrefixKeyedDirectThreads()
        }
    }

    func attach(session: MeshCoreSession, deviceProfileID: String, selfName: String) {
        messaging.attach(session: session, deviceProfileID: deviceProfileID, selfName: selfName)
        contacts.attach(session: session, deviceProfileID: deviceProfileID)
        channels.attach(session: session, deviceProfileID: deviceProfileID)
        repeaterAdmin.attach(session: session)
        remoteCLI.attach(session: session)
        nodeConfig.attach(session: session)
        diagnostics.attach(session: session, deviceProfileID: deviceProfileID)
        pendingContacts.onAutoAdded = { [contacts] contact in
            contacts.mirror(contact, deviceProfileID: deviceProfileID)
        }
        pendingContacts.attach(session: session)
    }

    func updateSelfDisplayName(_ name: String) {
        messaging.updateSelfDisplayName(name)
    }

    /// Unlike the other services, `LocalNodeCLIService` talks to the
    /// `DeviceConnection` directly (reading its already-cached `selfInfo`/
    /// `deviceInfo`, calling through its `currentSession`) rather than a raw
    /// `MeshCoreSession` — it reuses the app's own already-verified typed
    /// operations instead of its own protocol calls, so it needs the richer
    /// object. The connection itself is stable across reconnects, so this
    /// only needs to run once, at construction, not on every new session.
    func attachConnection(_ connection: DeviceConnection) {
        contacts.onInitialSyncProgress = { [weak connection] session, loaded, total in
            connection?.updateContactSync(for: session, loaded: loaded, total: total)
        }
        messaging.onMessageSaveFailureChanged = { [weak connection] failed in
            connection?.hasUnsavedIncomingMessages = failed
        }
        messaging.onInitialSyncProgress = { [weak connection] session, loaded in
            connection?.updateMessageSync(for: session, loaded: loaded)
        }
        connection.onSessionStopped = { [weak self] in self?.detachSession() }
        localNodeCLI.attach(connection: connection)
        wardrive.attach(connection: connection)
    }

    // Keep connection-level bindings for a later manual reconnect.
    private func detachSession() {
        messaging.detach()
        contacts.detach()
        channels.detach()
        diagnostics.detach()
        repeaterAdmin.detach()
        remoteCLI.detach()
        pendingContacts.detach()
        nodeConfig.detach()
        if wardrive.isRunning { wardrive.stop() }
    }

    func detach() {
        detachSession()
        localNodeCLI.detach()
    }
}
