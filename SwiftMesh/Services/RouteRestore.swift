import Foundation
import MeshCore

@MainActor
enum RouteRestore {
    enum Outcome: Equatable {
        case alreadyActive, restored
    }

    enum Failure: LocalizedError {
        case incompatible, missing, unverified
        var errorDescription: String? {
            switch self {
            case .incompatible: "Reconnect the original radio with matching radio settings and select a recent route."
            case .missing: "Could not confirm this contact on the radio. Refresh contacts and try again."
            case .unverified: "The route may have changed. Readback did not confirm the saved path. Refresh contacts before retrying."
            }
        }
    }

    /// Only a fresh contact can supply the other fields of this full-record write.
    @discardableResult
    static func apply(_ route: ContactRoute, profile: String, key: Data,
                      now: () -> Date = { .now },
                      currentNetwork: () -> RouteNetwork?,
                      read: () async throws -> MeshContact?,
                      write: (MeshContact) async throws -> Void,
                      mirror: (MeshContact) -> Void) async throws -> Outcome {
        func compatible() -> Bool {
            !Task.isCancelled && route.profile == profile && route.contactKey == key &&
            route.canRestore(on: currentNetwork(), now: now())
        }
        guard compatible() else { throw Failure.incompatible }
        guard let source = try await read(), source.publicKey == key else { throw Failure.missing }
        guard compatible() else { throw Failure.incompatible }
        // A fresh exact match verifies the setting without rewriting flags
        // or other contact fields. The encoded hop width matters too.
        if source.outPathLength == route.path.length, source.outPath == route.path.bytes {
            mirror(source)
            return .alreadyActive
        }
        let replacement = MeshContact(id: source.id, publicKey: key, type: source.type,
            typeRawValue: source.typeRawValue, flags: source.flags,
            outPathLength: route.path.length, outPath: route.path.bytes,
            advertisedName: source.advertisedName, lastAdvertisement: source.lastAdvertisement,
            latitude: source.latitude, longitude: source.longitude, lastModified: source.lastModified)
        do {
            try await write(replacement)
            guard compatible(), let stored = try await read(), stored.publicKey == key,
                  compatible() else { throw Failure.unverified }
            mirror(stored)
            guard stored.outPathLength == route.path.length,
                  stored.outPath == route.path.bytes else { throw Failure.unverified }
            return .restored
        } catch {
            throw Failure.unverified
        }
    }
}
