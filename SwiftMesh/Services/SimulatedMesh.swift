#if DEBUG
import CoreLocation
import Foundation
import MeshCore
import Observation

/// Deliberately has no session, transport, SwiftData container or GPS manager.
@MainActor @Observable
final class SimulatedMesh {
    enum Site: String, CaseIterable {
        case north = "North", south = "South", unavailable = "No GPS"

        var point: RouteOrigin? {
            guard self != .unavailable else { return nil }
            return RouteOrigin(.init(latitude: self == .north ? 35.98 : 35.86, longitude: -83.94),
                               accuracy: 35, timestamp: .now)
        }
    }

    let profile = "simulation"
    let history = RouteHistory(simulatedProfile: "simulation")
    let key = Data(repeating: 0xfa, count: 32)
    let network = RouteNetwork(SelfInfo(advertisementType: 1, txPower: 1, maxTxPower: 10,
        publicKey: Data(repeating: 0x54, count: 32), latitude: 0, longitude: 0, multiAcks: 0,
        advertisementLocationPolicy: 0, telemetryModeEnvironment: 0, telemetryModeLocation: 0,
        telemetryModeBase: 0, manualAddContacts: false, radioFrequency: 910.525, radioBandwidth: 62.5,
        radioSpreadingFactor: 7, radioCodingRate: 5, name: "Simulator"))
    let destination: PersistedContact
    let index: RepeaterResolver.Index
    var site = Site.north
    var selection: UUID?
    var mismatch = false
    var result = "Choose a location and find the best route."
    private(set) var active: MeshContact

    init() {
        let now = Date()
        let name = "Demo Ridge"
        destination = PersistedContact(id: "simulated", deviceProfileID: "simulation", publicKeyHex: key.hexString,
            typeRawValue: 2, flagsRawValue: 0, advertisedName: name, lastAdvertisement: now, lastModified: now,
            latitude: 35.92, longitude: -83.86, outPathLength: 255, outPathHex: "")
        active = MeshContact(id: key.hexString, publicKey: key, type: .repeater, flags: [],
            outPathLength: 255, outPath: Data(), advertisedName: name, lastAdvertisement: now,
            latitude: 35.92, longitude: -83.86, lastModified: now)
        func relay(_ prefix: String, _ name: String, _ lat: Double) -> RepeaterResolver.Candidate {
            .init(keyHex: prefix.padding(toLength: 64, withPad: "0", startingAt: 0),
                name: name, typeRawValue: 2, latitude: lat, longitude: -83.9, lastHeard: now)
        }
        index = RepeaterResolver.Index([relay("a1", "North Pass", 35.96), relay("b2", "South Pass", 35.89),
                                        relay("cc01", "East", 35.92), relay("cc02", "West", 35.94)])
        func seed(_ bytes: [UInt8], _ site: Site, count: Int, days: Double, width: Int = 1) {
            let length = encodePathLen(hashSize: width, hopCount: bytes.count / width)
            guard let path = OutboundPath(length: length, bytes: Data(bytes)) else { return }
            for _ in 0..<count {
                history.record(profile: profile, contact: key, network: network, path: path,
                               origin: site.point, success: true, at: now.addingTimeInterval(-days * 86400))
            }
        }
        seed([0xee], .north, count: 1, days: 95)
        seed([0xcc, 0xff], .unavailable, count: 1, days: 4)
        seed([0xa1, 0, 0xcc, 1], .north, count: 2, days: 7, width: 2)
        seed([0xb2, 0, 0, 0xcc, 2, 0], .south, count: 2, days: 7, width: 3)
        seed([], .unavailable, count: 2, days: 2)
        seed([0xb2], .south, count: 6, days: 1)
        seed([0xa1], .north, count: 5, days: 1)
        selection = best?.id
    }

    var recommendation: RouteRecommendation? {
        history.recommendation(profile: profile, contact: key, network: network, here: site.point)
    }

    var best: ContactRoute? { recommendation?.route }

    var selected: ContactRoute? { history.routes.first { $0.id == selection } }

    func restore() async {
        guard let selected else { return }
        do {
            let outcome = try await RouteRestore.apply(selected, profile: profile, key: key, currentNetwork: { network },
                read: { active }, write: { if !mismatch { active = $0 } }, mirror: { _ in })
            result = outcome == .alreadyActive
                ? "The simulated path is already active. No write was needed."
                : "Simulated readback confirmed."
        } catch { result = "Simulation · " + error.localizedDescription }
    }

    func savedSite(for route: ContactRoute) -> Site {
        guard route.origin != nil else { return .unavailable }
        return Site.allCases.first { (route.distance(from: $0.point) ?? .infinity) <= 400 } ?? .unavailable
    }

    var activePath: OutboundPath? {
        OutboundPath(length: active.outPathLength, bytes: active.outPath)
    }

    var activeLabel: String {
        guard let activePath else { return "Flood" }
        return activePath.hops.isEmpty ? "Direct" : activePath.hops.joined(separator: " → ")
    }

    func test(success: Bool) {
        guard let path = activePath else {
            result = "Restore a direct path before testing."
            return
        }
        let outcome = history.record(profile: profile, contact: key, network: network,
                                     path: path, origin: site.point, success: success)
        let message = success ? "Simulated direct reply." : outcome.timeoutMessage
        result = "\(activeLabel) · \(site.rawValue) · \(message)"
    }
}
#endif
