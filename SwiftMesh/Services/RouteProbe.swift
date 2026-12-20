import Foundation
import MeshCore

/// A probe never switches the radio to a historical path. The operator
/// must explicitly restore an inactive route before testing that route.
enum RouteProbe: Equatable {
    case status(ContactType)
    case telemetry

    init?(type: UInt8) {
        switch type {
        case ContactType.room.rawValue: self = .status(.room)
        case ContactType.repeater.rawValue: self = .status(.repeater)
        case 4: self = .telemetry
        default: return nil
        }
    }

    func matches(_ fresh: MeshContact, key: Data, expected: OutboundPath?) -> Bool {
        guard key.count == 32, key == fresh.publicKey, Self(type: fresh.typeRawValue) == self else { return false }
        if let expected {
            return expected.isValid && expected.length == fresh.outPathLength && expected.bytes == fresh.outPath
        }
        return fresh.isFloodPath
    }

    /// Capture what the operator sees. The age of a history row controls
    /// restore eligibility, never testing the radio's existing setting.
    struct Target {
        let profile: String
        let key: Data
        let network: RouteNetwork
        let path: OutboundPath?

        @MainActor init?(_ contact: PersistedContact, network: RouteNetwork?) {
            guard let network, let key = Data(hexString: contact.publicKeyHex), key.count == 32 else { return nil }
            let path = OutboundPath(contact)
            guard path != nil || contact.isFloodPath else { return nil }
            self.profile = contact.deviceProfileID
            self.key = key
            self.network = network
            self.path = path
        }

        @MainActor func matches(_ contact: PersistedContact) -> Bool {
            guard contact.deviceProfileID == profile, Data(hexString: contact.publicKeyHex) == key else { return false }
            if let path { return OutboundPath(contact) == path }
            return contact.isFloodPath
        }
    }

    @MainActor func run(connection: DeviceConnection, contact: PersistedContact,
                        target: Target, services: DeviceServices) async -> String {
        let profile = target.profile
        let key = target.key
        let network = target.network
        let expected = target.path
        guard let session = connection.currentSession, connection.profileID == profile,
              connection.state == .connected, connection.selfInfo.map(RouteNetwork.init) == network,
              target.matches(contact), Self(type: contact.typeRawValue) == self else {
            return "The radio or contact changed. Review the current path. No test sent."
        }
        let operation = RouteHistory.shared.beginOperation(profile: profile, contact: key)
        func current() -> Bool {
            !Task.isCancelled && connection.currentSession === session && connection.state == .connected &&
                connection.profileID == profile && connection.selfInfo.map(RouteNetwork.init) == network &&
                contact.modelContext != nil && !contact.isDeleted && contact.deviceProfileID == profile &&
                Data(hexString: contact.publicKeyHex) == key && operation.isValid
        }
        do {
            guard await connection.refreshNodeInfo(), current(),
                  let fresh = try await session.getContact(publicKey: key), current(), fresh.publicKey == key else {
                return "Could not verify the radio and contact. No test sent."
            }
            guard matches(fresh, key: key, expected: expected), target.matches(contact),
                  Self(type: contact.typeRawValue) == self else {
                services.contacts.mirror(fresh, deviceProfileID: profile)
                return "The radio’s contact changed. Review the refreshed route. No test sent."
            }
            guard let observation = RouteObservation(connection, session, contact) else {
                return "Could not confirm the contact. No test sent."
            }
            let evidence = BinaryRouteEvidence()
            let start = Date()
            let replied: Bool
            do {
                switch self {
                case let .status(type):
                    _ = try await session.requestStatus(from: key, type: type, evidence: evidence, retry: false)
                case .telemetry:
                    _ = try await session.requestTelemetry(from: key, evidence: evidence, retry: false)
                }
                replied = true
            } catch MeshCoreError.timeout {
                replied = false
            }
            let elapsed = Date().timeIntervalSince(start)
            return await finishTest(replied: replied, elapsed: elapsed, sent: evidence.kind,
                key: key, expected: expected, current: current,
                targetMatches: { target.matches(contact) && Self(type: contact.typeRawValue) == self },
                read: { try await session.getContact(publicKey: key) },
                note: observation.note, finish: { await observation.finish(success: $0, sent: $1) })
        } catch {
            return "Route test could not be verified. " + error.userSentence
        }
    }

    /// Keep the over-the-air result separate from the local readback.
    /// A timeout reading the companion must never count as a failed hop.
    @MainActor
    func finishTest(replied: Bool, elapsed: TimeInterval, sent: BinaryRouteEvidence.Kind,
                    key: Data, expected: OutboundPath?, current: () -> Bool,
                    targetMatches: () -> Bool, read: () async throws -> MeshContact?,
                    note: (String) -> Void,
                    finish: (Bool, BinaryRouteEvidence.Kind) async -> Void) async -> String {
        let discarded = "Session changed. Result discarded."
        guard current() else { return discarded }
        let result = replied ? String(format: "Reply received in %.2f seconds.", elapsed)
                             : "No reply before timeout. Check coverage and the node’s access settings."
        if sent == .direct {
            let stored = try? await read()
            guard current() else { return discarded }
            guard let expected, let stored, targetMatches(),
                  matches(stored, key: key, expected: expected) else {
                let reason = replied ? "Reply received, but the active path could not be verified. History unchanged."
                                     : "Timeout not counted. Could not verify the active path."
                note(reason)
                return result + (replied ? " Route unverified." : " Route unverified. Timeout not counted.")
            }
        }
        await finish(replied, sent)
        return current() ? result : discarded
    }
}
