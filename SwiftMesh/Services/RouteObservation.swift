import Foundation
import MeshCore
import SwiftData

enum RouteDecision: Equatable {
    case record, refresh, skip

    static func decide(sent: BinaryRouteEvidence.Kind, before: OutboundPath?,
                       after: OutboundPath?, success: Bool) -> Self {
        if sent == .direct, let before, before == after { return .record }
        if success && sent != .unknown { return .refresh }
        return .skip
    }
}

/// Never substitute a later fix for the operator position at send time.
struct CapturedRouteOrigin {
    let point: RouteOrigin
    let authorizationRevision: Int

    enum Decision: Equatable {
        case record(RouteOrigin?)
        case skipTimeout
    }

    func resolve(authorized: Bool, revision: Int, success: Bool) -> Decision {
        if authorized && revision == authorizationRevision { return .record(point) }
        // Never transfer a formerly located timeout to an unlocated row.
        return success ? .record(nil) : .skipTimeout
    }
}

/// Capture the mirrored setting before the send. A flood reply can teach
/// the radio a path, but only a subsequent direct reply verifies that path.
@MainActor
struct RouteObservation {
    private let connection: DeviceConnection
    private let session: MeshCoreSession
    private let contact: PersistedContact
    private let profile: String
    private let key: Data
    private let network: RouteNetwork
    private let path: OutboundPath?
    private let captured: CapturedRouteOrigin?
    private let operation: RouteHistory.OperationToken

    init?(_ connection: DeviceConnection?, _ session: MeshCoreSession, _ contact: PersistedContact) {
        guard let connection, connection.state == .connected, connection.currentSession === session,
              let info = connection.selfInfo, contact.modelContext != nil, !contact.isDeleted,
              contact.deviceProfileID == connection.profileID,
              let key = Data(hexString: contact.publicKeyHex), key.count == 32 else {
            bleLog("Route observation skipped: disconnected or invalid contact")
            return nil
        }
        self.connection = connection
        self.session = session
        self.contact = contact
        self.profile = connection.profileID
        self.key = key
        self.network = RouteNetwork(info)
        self.path = OutboundPath(contact)
        self.operation = RouteHistory.shared.beginOperation(profile: connection.profileID, contact: key)
        if RouteHistory.shared.locationEnabled(connection.profileID), let point = RouteOrigin.current() {
            self.captured = CapturedRouteOrigin(point: point,
                authorizationRevision: LocationManager.shared.authorizationRevision)
        } else {
            self.captured = nil
        }
    }

    private var current: Bool {
        !Task.isCancelled && operation.isValid &&
        connection.state == .connected && connection.currentSession === session &&
        connection.profileID == profile && connection.selfInfo.map(RouteNetwork.init) == network &&
        contact.modelContext != nil && !contact.isDeleted && contact.deviceProfileID == profile &&
        Data(hexString: contact.publicKeyHex) == key
    }

    func note(_ message: String) {
        guard current else {
            bleLog("Route observation skipped: session, settings or contact changed")
            return
        }
        RouteHistory.shared.note(message, profile: profile, contact: key)
    }

    func finish(success: Bool, sent: BinaryRouteEvidence.Kind) async {
        guard current else { note(""); return }
        switch RouteDecision.decide(sent: sent, before: path, after: OutboundPath(contact), success: success) {
        case .record:
            guard let path else { return }
            let store = RouteHistory.shared
            let decision = captured?.resolve(authorized: LocationManager.shared.authorizedForOrigins,
                                             revision: LocationManager.shared.authorizationRevision,
                                             success: success) ?? .record(nil)
            guard case let .record(origin) = decision else {
                note("Timeout not counted. Location access changed during the request.")
                return
            }
            let result = store.record(profile: profile, contact: key, network: network,
                                      path: path, origin: origin, success: success)
            if !success {
                note(result.timeoutMessage)
            } else if result == .saveFailed {
                note("Direct reply received. Saving route history failed.")
            } else if case .saved = result {
                if origin != nil {
                    note("Direct reply confirmed. Saved with a location.")
                } else if captured != nil {
                    note("Direct reply confirmed. Location access changed. Saved without a location.")
                } else {
                    note(store.locationEnabled(profile) ? "Direct reply confirmed. No usable location at send time." :
                        "Direct reply confirmed. Location recording was off.")
                }
            } else {
                note("Invalid route details. History unchanged.")
            }
        case .refresh:
            // Only read the local companion. Never replay a login, message
            // or request to test the newly discovered route automatically.
            guard let fresh = try? await session.getContact(publicKey: key), current,
                  fresh.publicKey == key, let context = contact.modelContext else {
                note("Reply received. Could not read the current path. Refresh contacts.")
                return
            }
            ContactSyncService(modelContext: context).mirror(fresh, deviceProfileID: profile)
            let reason = sent == .flood ? "Flood reply." : "Path changed or retries were mixed."
            note(reason + (fresh.isFloodPath ? " No direct route yet." :
                " Current path refreshed. Confirm it with a direct reply."))
        case .skip:
            note(success ? "Reply received without route evidence. History unchanged." :
                "No confirmed direct reply. History unchanged.")
        }
    }

    /// Preserve the underlying API's error and response for existing callers.
    static func query<T: Sendable>(_ connection: DeviceConnection?, _ session: MeshCoreSession,
                                   _ contact: PersistedContact,
                                   perform: (BinaryRouteEvidence) async throws -> T) async throws -> T {
        let observation = RouteObservation(connection, session, contact)
        let evidence = BinaryRouteEvidence()
        do {
            let result = try await perform(evidence)
            await observation?.finish(success: true, sent: evidence.kind)
            return result
        } catch {
            if case MeshCoreError.timeout = error {
                await observation?.finish(success: false, sent: evidence.kind)
            } else {
                observation?.note("Request failed before a matching reply. History unchanged.")
            }
            throw error
        }
    }
}

extension OutboundPath {
    @MainActor init?(_ contact: PersistedContact) {
        guard let bytes = contact.outPathHex.isEmpty ? Data() : Data(hexString: contact.outPathHex) else { return nil }
        self.init(length: contact.outPathLength, bytes: bytes)
    }
}
