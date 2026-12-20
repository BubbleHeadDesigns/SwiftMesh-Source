import CoreLocation
import Foundation
import MeshCore
import Testing
@testable import SwiftMesh

@MainActor
struct RouteHistoryTests {
    let key = Data(repeating: 11, count: 32)
    let network = RouteNetwork(SelfInfo(advertisementType: 1, txPower: 1, maxTxPower: 10,
        publicKey: Data(repeating: 9, count: 32), latitude: 0, longitude: 0, multiAcks: 0,
        advertisementLocationPolicy: 0, telemetryModeEnvironment: 0, telemetryModeLocation: 0,
        telemetryModeBase: 0, manualAddContacts: false, radioFrequency: 910.525, radioBandwidth: 62.5,
        radioSpreadingFactor: 7, radioCodingRate: 5, name: "test"))

    @Test func encodedLengths() {
        #expect(OutboundPath(length: 0, bytes: Data())?.hops == [])
        #expect(OutboundPath(length: 0xff, bytes: Data()) == nil)
        #expect(OutboundPath(length: 0xc0, bytes: Data()) == nil)
        #expect(OutboundPath(length: 0x82, bytes: Data([1,2,3,4,5,6]))?.hops == ["010203", "040506"])
        #expect(OutboundPath(length: 0x41, bytes: Data([1])) == nil)
        #expect(OutboundPath(length: 0x96, bytes: Data(repeating: 1, count: 66)) == nil)
    }

    @Test func locationRankingAndPrivacy() throws {
        let now = Date()
        let a = CLLocationCoordinate2D(latitude: 35, longitude: -84)
        let here = try #require(RouteOrigin(a, accuracy: 25, timestamp: now))
        #expect(RouteOrigin(a, accuracy: 300, timestamp: now) == nil)
        #expect(RouteOrigin(a, accuracy: 10, timestamp: now.addingTimeInterval(-180)) == nil)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let path = try #require(OutboundPath(length: 1, bytes: Data([4])))
        let other = try #require(OutboundPath(length: 1, bytes: Data([8])))
        let first = RouteHistory(file: file, defaults: defaults)
        first.record(profile: "a", contact: key, network: network, path: path, origin: here, success: false)
        #expect(first.routes.isEmpty)
        first.record(profile: "b", contact: key, network: network, path: path, origin: here, success: true)
        #expect(first.routes.first?.origin == nil)
        defaults.set(["a"], forKey: "routeOriginProfiles")
        let store = RouteHistory(file: file, defaults: defaults)
        for route in [path, other] {
            let origin = route == path ? here : RouteOrigin(.init(latitude: 36, longitude: -84), accuracy: 20, timestamp: now)
            store.record(profile: "a", contact: key, network: network, path: route, origin: origin, success: true, at: now)
        }
        store.record(profile: "a", contact: key, network: network, path: path, origin: here, success: false, at: now)
        #expect(store.best(profile: "a", contact: key, network: network, here: here, now: now)?.path == path)
        #expect(store.best(profile: "a", contact: key, network: network, here: nil, now: now)?.path == other)
        #expect(store.best(profile: "a", contact: key, network: network, here: here, now: now.addingTimeInterval(91*86400)) == nil)
        #expect(store.best(profile: "a", contact: Data(), network: network, here: here) == nil)
        #expect(RouteHistory(file: file, defaults: defaults).routes.count == 3)
        store.clear(profile: "a", contact: key)
        #expect(RouteHistory(file: file, defaults: defaults).routes.map(\.profile) == ["b"])
    }
}

extension RouteHistoryTests {
    @Test(arguments: [UInt8(0), 0x41, 0x81])
    func restoreRequiresExactReadback(length: UInt8) async throws {
        let bytes = Data(repeating: 7, count: length == 0 ? 0 : Int(length >> 6) + 1)
        let path = try #require(OutboundPath(length: length, bytes: bytes))
        let route = ContactRoute(id: UUID(), profile: "test", contactKey: key, network: network,
            path: path, successes: 1, failures: 0, lastSuccess: .now, lastAttempt: .now)
        let source = MeshContact(id: key.hexString, publicKey: key, type: .chat, typeRawValue: 99,
            flags: .init(rawValue: 3), outPathLength: 255, outPath: Data(), advertisedName: "fresh",
            lastAdvertisement: .now, latitude: 34, longitude: 12, lastModified: .now)
        var stored = source
        var mirrored: MeshContact?
        try await RouteRestore.apply(route, profile: "test", key: key, currentNetwork: { network },
            read: { stored }, write: { stored = $0 }, mirror: { mirrored = $0 })
        #expect(mirrored == stored)
        #expect(stored.outPathLength == length && stored.outPath == bytes)
        #expect(stored.flags == source.flags && stored.typeRawValue == 99)
        #expect(stored.advertisedName == "fresh" && stored.latitude == 34)
        #expect(PacketBuilder.updateContact(stored)[35] == length)
        do {
            try await RouteRestore.apply(route, profile: "test", key: key, currentNetwork: { network },
                read: { source }, write: { _ in }, mirror: { mirrored = $0 })
            Issue.record("Unchanged flood path reported as verified")
        } catch RouteRestore.Failure.unverified {
            #expect(mirrored == source)
        }
        var connected = true
        do {
            try await RouteRestore.apply(route, profile: "test", key: key, currentNetwork: { connected ? network : nil },
                read: { connected = false; return source }, write: { _ in Issue.record("Unexpected write") },
                mirror: { _ in Issue.record("Unexpected mirror") })
            Issue.record("Disconnect ignored")
        } catch RouteRestore.Failure.incompatible {}
    }
}

extension RouteHistoryTests {
    @Test func nearbyAndRelevantRetention() throws {
        let now = Date()
        let here = try #require(RouteOrigin(.init(latitude: 35, longitude: -84), accuracy: 20, timestamp: now))
        let path = try #require(OutboundPath(length: 0x41, bytes: Data([1, 2])))
        let route = ContactRoute(id: UUID(), profile: "test", contactKey: key, network: network,
            path: path, successes: 1, failures: 0, lastSuccess: now, lastAttempt: now)
        func entry(_ id: String, days: Double, lat: Double? = nil) -> HeardNodeDirectory.Entry {
            .init(publicKeyHex: id, name: id, typeRawValue: 2, latitude: lat, longitude: -84,
                  lastHeard: now.addingTimeInterval(-days * 86400))
        }
        let entries = [entry("ff", days: 0), entry("bb", days: 1, lat: 35),
                       entry("0102", days: 1), entry(key.hexString, days: 2),
                       entry("0304aa", days: 40, lat: 35)]
        let keep = DiscoveryRanking.retained(entries, limit: 3, routes: [route], here: here, now: now)
        #expect(keep.map(\.name) == [key.hexString, "0102", "bb"])
        let offline = DiscoveryRanking.retained(entries, limit: 1, routes: [], here: nil, now: now)
        #expect(offline.first?.name == "ff")
    }

    @Test func distanceRejectsAmbiguousPrefix() throws {
        let here = try #require(RouteOrigin(.init(latitude: 35, longitude: -84), accuracy: 20, timestamp: .now))
        let prefix = String(repeating: "a", count: 16)
        let full = prefix + String(repeating: "1", count: 48)
        let first = RepeaterResolver.Candidate(keyHex: full, name: "first", typeRawValue: 2,
            latitude: 35, longitude: -84, lastHeard: .now)
        let other = RepeaterResolver.Candidate(keyHex: prefix + String(repeating: "2", count: 48),
            name: "unknown", typeRawValue: 2, latitude: nil, longitude: nil, lastHeard: .now)
        #expect(DiscoveryRanking.distances([first], here: here)[prefix] == 0)
        let both = DiscoveryRanking.distances([first, other], here: here)
        #expect(both[prefix] == nil && both[full] == 0)
        #expect(DiscoveryRanking.distance(here, 0, 0) == nil)
        #expect(DiscoveryRanking.distance(here, 91, 0) == nil)
    }
}

extension RouteHistoryTests {
    @Test func boundedReloadAndProfileIsolation() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let now = Date()
        var rows = try (0..<52).map { index in
            let path = try #require(OutboundPath(length: 1, bytes: Data([UInt8(index)])))
            return ContactRoute(id: UUID(), profile: "a", contactKey: key, network: network,
                                path: path, successes: 1, failures: 0, lastSuccess: now, lastAttempt: now)
        }
        rows.insert(rows[0], at: 1)
        rows[2].successes = -1
        try JSONEncoder().encode(rows).write(to: file)
        let store = RouteHistory(file: file)
        #expect(store.routes.count == 50)
        #expect(Set(store.routes.map(\.id)).count == 50)
        #expect(store.routes.last?.path.bytes == Data([50]))
        #expect(store.best(profile: "b", contact: key, network: network, here: nil) == nil)
        store.record(profile: "b", contact: key, network: network, path: rows[0].path, origin: nil, success: true)
        store.clear(profile: "a")
        #expect(RouteHistory(file: file).routes.map(\.profile) == ["b"])
    }
}

extension RouteHistoryTests {
    @Test func stationaryRefreshBeforeExpiry() {
        let now = Date()
        #expect(OriginRefreshDemand.needsRefresh(timestamp: nil, accuracy: nil, now: now))
        #expect(!OriginRefreshDemand.needsRefresh(timestamp: now, accuracy: 200, now: now))
        #expect(OriginRefreshDemand.needsRefresh(timestamp: now, accuracy: 201, now: now))
        #expect(OriginRefreshDemand.needsRefresh(timestamp: now.addingTimeInterval(-80), accuracy: 10, now: now))
        #expect(OriginRefreshDemand.needsRefresh(timestamp: now.addingTimeInterval(60), accuracy: 10, now: now))
    }
}

extension RouteHistoryTests {
    @Test func floodDiscoveryIsNotDirectEvidence() throws {
        let direct = try #require(OutboundPath(length: 0, bytes: Data()))
        let relay = try #require(OutboundPath(length: 1, bytes: Data([2])))
        #expect(RouteDecision.decide(sent: .flood, before: nil, after: direct, success: true) == .refresh)
        #expect(RouteDecision.decide(sent: .mixed, before: direct, after: direct, success: true) == .refresh)
        #expect(RouteDecision.decide(sent: .direct, before: direct, after: relay, success: true) == .refresh)
        #expect(RouteDecision.decide(sent: .direct, before: direct, after: direct, success: true) == .record)
        #expect(RouteDecision.decide(sent: .direct, before: relay, after: relay, success: false) == .record)
        #expect(RouteDecision.decide(sent: .unknown, before: relay, after: relay, success: true) == .skip)
        #expect(RouteDecision.decide(sent: .flood, before: nil, after: nil, success: false) == .skip)
    }
}

extension RouteHistoryTests {
    @Test func probesRequireMatchingRadioRecord() throws {
        let node = MeshContact(id: key.hexString, publicKey: key, type: .repeater, flags: [],
            outPathLength: 0, outPath: Data(), advertisedName: "test",
            lastAdvertisement: .now, latitude: 0, longitude: 0, lastModified: .now)
        let direct = try #require(OutboundPath(length: 0, bytes: Data()))
        let probe = try #require(RouteProbe(type: node.typeRawValue))
        #expect(probe == .status(.repeater))
        #expect(RouteProbe(type: 1) == nil)
        #expect(RouteProbe(type: 4) == .telemetry)
        #expect(probe.matches(node, key: key, expected: direct))
        #expect(!probe.matches(node, key: key, expected: nil))
        #expect(!probe.matches(node, key: Data(repeating: 2, count: 32), expected: direct))
        #expect(!RouteProbe.telemetry.matches(node, key: key, expected: direct))
        #expect(!probe.matches(node, key: key, expected: OutboundPath(length: 1, bytes: Data([9]))))
    }
}

#if DEBUG
extension RouteHistoryTests {
    @Test func routeDiagramKeepsGapsAndMarksDirectoryOnlyRelays() throws {
        let mesh = SimulatedMesh()
        let path = try #require(mesh.history.routes.first { $0.path.hops == ["a100", "cc01"] })
        let known = RouteDiagram(route: path, contact: mesh.destination, index: mesh.index).stops
        #expect(known.count == 4)
        #expect(known[1].label.contains("North Pass"))
        #expect(known[2].label.contains("East"))
        for i in 1..<known.count {
            #expect(known[i].segment(from: known[i - 1])?.count == 2)
        }
        #expect(known[3].segment(from: known[1]) == nil)

        let gap = try #require(mesh.history.routes.first { $0.path.hops == ["cc", "ff"] })
        let unresolved = RouteDiagram(route: gap, contact: mesh.destination, index: mesh.index).stops
        #expect(unresolved[1].label.contains("Ambiguous"))
        #expect(unresolved[2].label.contains("Unknown"))
        #expect(unresolved[1].coordinate == nil && unresolved[2].coordinate == nil)
        #expect(unresolved[3].segment(from: unresolved[2]) == nil)

        var directory = try #require(mesh.index.relays(matching: "cc01").first)
        directory.fromMap = true
        let local = try #require(mesh.index.relays(matching: "a100").first)
        let mixed = RouteDiagram(route: path, contact: mesh.destination, index: .init([local, directory])).stops
        #expect(mixed[2].directoryOnly && mixed[2].coordinate != nil)
        #expect(mixed[2].label.contains("map only"))
        #expect(mixed[1].segment(from: mixed[0]) != nil)
        #expect(mixed[2].segment(from: mixed[1]) == nil)
        #expect(mixed[3].segment(from: mixed[2]) == nil)
    }

    @Test func simulatedOriginsStayDistinctAfterMoving() async throws {
        let mesh = SimulatedMesh()
        let north = try #require(mesh.selected)
        #expect(mesh.savedSite(for: north) == .north)
        await mesh.restore()
        mesh.site = .south
        mesh.test(success: true)
        mesh.site = .unavailable
        mesh.test(success: true)
        let samePath = mesh.history.routes.filter { $0.path == north.path }
        #expect(samePath.map { mesh.savedSite(for: $0) } == [.unavailable, .south, .north])
        #expect(samePath.map(\.successes) == [1, 1, north.successes])
        mesh.test(success: false)
        let updated = mesh.history.routes.filter { $0.path == north.path }
        #expect(updated.map(\.failures) == [1, 0, 0])
    }

    @Test func simulatedMultiHopAccounting() async throws {
        let mesh = SimulatedMesh()
        let north = try #require(mesh.history.routes.first { $0.path.hops == ["a100", "cc01"] })
        let south = try #require(mesh.history.routes.first { $0.path.hops == ["b20000", "cc0200"] })
        mesh.selection = north.id
        await mesh.restore()
        #expect(mesh.activePath == north.path)
        #expect(mesh.activeLabel == "a100 → cc01")
        mesh.selection = south.id
        mesh.mismatch = true
        await mesh.restore()
        #expect(mesh.activePath == north.path)
        mesh.test(success: false)
        #expect(mesh.history.routes.first?.id == north.id)
        #expect(mesh.history.routes.first?.failures == 1)
        #expect(mesh.selected?.failures == 0)
        #expect(mesh.result.contains(RouteHistory.RecordResult.saved(timeouts: 1).timeoutMessage))
        mesh.site = .south
        mesh.test(success: false)
        #expect(mesh.result.contains(RouteHistory.RecordResult.originMismatch.timeoutMessage))
        #expect(mesh.history.routes.first?.failures == 1)
        mesh.mismatch = false
        await mesh.restore()
        #expect(mesh.activePath == south.path)
        #expect(mesh.activeLabel == "b20000 → cc0200")
        mesh.test(success: true)
        #expect(mesh.selected?.successes == 3)
        mesh.test(success: false)
        #expect(mesh.selected?.failures == 1)
        #expect(mesh.history.routes.count == 7)
    }

    @Test func simulatedMeshUsesRealScoringAndRestore() async throws {
        let mesh = SimulatedMesh()
        #expect(mesh.history.routes.count == 7)
        #expect(mesh.best?.path.hops == ["a1"])
        mesh.site = .south
        #expect(mesh.best?.path.hops == ["b2"])
        mesh.selection = mesh.best?.id
        mesh.mismatch = true
        await mesh.restore()
        #expect(mesh.active.isFloodPath)
        mesh.mismatch = false
        await mesh.restore()
        #expect(mesh.active.outPath == Data([0xb2]))
        mesh.test(success: false)
        #expect(mesh.selected?.failures == 1)
        mesh.test(success: true)
        #expect(mesh.selected?.successes == 7)
        #expect(mesh.index.relays(matching: "cc").count == 2)
        #expect(mesh.index.relays(matching: "ff").isEmpty)
        #expect(mesh.history.routes.last?.score(from: nil, now: .now) == nil)
    }
}
#endif

extension RouteHistoryTests {
    @Test func zeroHopTimeoutAccounting() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: url) }
        prefs.set(["test"], forKey: "routeOriginProfiles")
        let path = try #require(OutboundPath(length: 0, bytes: Data()))
        let here = try #require(RouteOrigin(.init(latitude: 35, longitude: -84), accuracy: 10, timestamp: .now))
        let away = try #require(RouteOrigin(.init(latitude: 36, longitude: -84), accuracy: 10, timestamp: .now))
        let store = RouteHistory(file: url, defaults: prefs)
        #expect(RouteDecision.decide(sent: .direct, before: path, after: path, success: false) == .record)
        func timeout(_ point: RouteOrigin?, at date: Date = .now) -> RouteHistory.RecordResult {
            store.record(profile: "test", contact: key, network: network, path: path,
                         origin: point, success: false, at: date)
        }
        #expect(timeout(nil) == .noPriorSuccess)
        #expect(store.routes.isEmpty)
        store.record(profile: "test", contact: key, network: network, path: path, origin: nil, success: true)
        for point in [here, away] {
            #expect(timeout(point) == .originMismatch)
        }
        #expect(store.routes.count == 1 && store.routes.first?.failures == 0)
        let now = Date()
        store.record(profile: "test", contact: key, network: network, path: path, origin: here, success: true, at: now)
        #expect(timeout(away) == .originMismatch)
        #expect(store.routes.count == 2 && store.routes.first?.failures == 0)
        #expect(timeout(here, at: now.addingTimeInterval(40)) == .saved(timeouts: 1))
        let saved = RouteHistory(file: url, defaults: prefs)
        let row = try #require(saved.routes.first)
        #expect(row.failures == 1 && row.successes == 1 && row.lastSuccess == now)
        #expect(row.lastAttempt == now.addingTimeInterval(40))
        #expect(saved.routes.last?.failures == 0)
        #expect(timeout(nil) == .saved(timeouts: 1))
        #expect(timeout(here) == .saved(timeouts: 2))
        // Force an I/O failure by treating the existing history file as a directory.
        let blocked = RouteHistory(file: url.appendingPathComponent("child"), defaults: prefs)
        let result = blocked.record(profile: "test", contact: key, network: network, path: path,
                                    origin: nil, success: true)
        #expect(result == .saveFailed)
        #expect(blocked.record(profile: "test", contact: key, network: network, path: path,
                               origin: nil, success: false) == .saveFailed)
    }
}

extension RouteHistoryTests {
    @Test func discoveryPressurePreservesUniqueEvidence() throws {
        let now = Date()
        let here = try #require(RouteOrigin(.init(latitude: 35, longitude: -84), accuracy: 15, timestamp: now))
        let path = try #require(OutboundPath(length: 0x42, bytes: Data([0xaa, 1, 0xbb, 2])))
        let route = ContactRoute(id: UUID(), profile: "test", contactKey: key, network: network,
            path: path, successes: 1, failures: 0, lastSuccess: now, lastAttempt: now)
        func node(_ prefix: String, days: Double, lat: Double? = nil, type: UInt8 = 2) -> HeardNodeDirectory.Entry {
            let hex = prefix.padding(toLength: 64, withPad: "0", startingAt: 0)
            return .init(publicKeyHex: hex, name: prefix, typeRawValue: type, latitude: lat,
                         longitude: -84, lastHeard: now.addingTimeInterval(-86400 * days))
        }
        let fresh = (0..<5000).map { node(String(format: "fe%06x", $0), days: 0) }
        let entries = fresh + [
            node("aa0101", days: 4), node("aa0102", days: 4),
            node("bb0201", days: 4), node("bb0202", days: 4, type: 1),
            node(key.hexString, days: 6), node("cc", days: 2, lat: 35)
        ]
        let kept = DiscoveryRanking.retained(entries, limit: 5000, routes: [route], here: here, now: now)
        #expect(kept.count == 5000)
        let promoted = Set(kept.map(\.name).filter { !$0.hasPrefix("fe") })
        #expect(promoted == Set(["bb0201", key.hexString, "cc"]))
        let weak = [node("aa0101", days: 0.5), node("aa0102", days: 4), node("ff", days: 0)]
        let winner = DiscoveryRanking.retained(weak, limit: 1, routes: [route], here: nil, now: now)
        #expect(winner.first?.name == "aa0101")
        let reversed = DiscoveryRanking.retained(entries.reversed(), limit: 5000, routes: [route], here: here, now: now)
        #expect(kept.map(\.publicKeyHex) == reversed.map(\.publicKeyHex))
        let offline = DiscoveryRanking.retained(entries, limit: 5000, routes: [], here: nil, now: now)
        #expect(offline.map(\.publicKeyHex) == fresh.map(\.publicKeyHex))
    }
}

extension RouteHistoryTests {
    @Test func pendingOperationsRespectContactAndRadioBoundaries() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["north"], forKey: "routeOriginProfiles")
        let store = RouteHistory(file: nil, defaults: defaults)
        let other = Data(repeating: 12, count: 32)
        let probe = store.beginOperation(profile: "north", contact: key)
        let observation = store.beginOperation(profile: "north", contact: key)
        let neighbor = store.beginOperation(profile: "north", contact: other)
        let secondRadio = store.beginOperation(profile: "south", contact: key)
        store.clear(profile: "north", contact: key)
        #expect(!probe.isValid && !observation.isValid)
        #expect(neighbor.isValid && secondRadio.isValid)

        let retry = store.beginOperation(profile: "north", contact: key)
        #expect(retry.isValid && !probe.isValid)
        store.setLocation(false, profile: "north")
        #expect(!retry.isValid && !neighbor.isValid && secondRadio.isValid)
        let afterToggle = store.beginOperation(profile: "north", contact: key)
        store.clear(profile: "north")
        #expect(!afterToggle.isValid && secondRadio.isValid)
        store.setConnected(false, profile: "south")
        store.setConnected(true, profile: "south")
        #expect(!secondRadio.isValid)
        #expect(store.beginOperation(profile: "south", contact: key).isValid)
    }

    @Test func completedOperationsReleaseTokens() {
        let store = RouteHistory(file: nil)
        weak var released: RouteHistory.OperationToken?
        autoreleasepool {
            let token = store.beginOperation(profile: "test", contact: key)
            released = token
            #expect(token.isValid)
        }
        #expect(released == nil)
    }
}

extension RouteHistoryTests {
    @Test(arguments: [UInt8(0), 0x02, 0x41, 0x81])
    func exactActivePathNeedsNoWrite(length: UInt8) async throws {
        let bytes = Data(repeating: 4, count: length == 0 ? 0 : length == 0x81 ? 3 : 2)
        let path = try #require(OutboundPath(length: length, bytes: bytes))
        let route = ContactRoute(id: UUID(), profile: "test", contactKey: key, network: network,
            path: path, successes: 1, failures: 0, lastSuccess: .now, lastAttempt: .now)
        let source = MeshContact(id: key.hexString, publicKey: key, type: .repeater, flags: [],
            outPathLength: length, outPath: bytes, advertisedName: "Current", lastAdvertisement: .now,
            latitude: 0, longitude: 0, lastModified: .now)
        var reads = 0
        var writes = 0
        var mirror: MeshContact?
        let outcome = try await RouteRestore.apply(route, profile: "test", key: key, currentNetwork: { network },
            read: { reads += 1; return source }, write: { _ in writes += 1 }, mirror: { mirror = $0 })
        #expect(outcome == .alreadyActive)
        #expect(reads == 1)
        #expect(writes == 0)
        #expect(mirror == source)
    }
}

extension RouteHistoryTests {
    @Test func restoreChecksEncodingAndInvalidationDuringReadback() async throws {
        let store = RouteHistory(file: nil)
        let bytes = Data([0xaa, 0xbb])
        let path = try #require(OutboundPath(length: 0x41, bytes: bytes))
        let route = ContactRoute(id: UUID(), profile: "test", contactKey: key, network: network,
            path: path, successes: 1, failures: 0, lastSuccess: .now, lastAttempt: .now)
        // The same bytes can describe two short hops or one longer prefix.
        let source = MeshContact(id: key.hexString, publicKey: key, type: .repeater, flags: [],
            outPathLength: 2, outPath: bytes, advertisedName: "Relay", lastAdvertisement: .now,
            latitude: 0, longitude: 0, lastModified: .now)
        for clearTarget in [true, false] {
            let token = store.beginOperation(profile: "test", contact: key)
            var written: MeshContact?
            var mirrored: MeshContact?
            do {
                let outcome = try await RouteRestore.apply(route, profile: "test", key: key,
                    currentNetwork: { token.isValid ? network : nil },
                    read: {
                        guard let written else { return source }
                        store.clear(profile: clearTarget ? "test" : "other", contact: key)
                        return written
                    }, write: { written = $0 }, mirror: { mirrored = $0 })
                #expect(!clearTarget)
                #expect(outcome == .restored)
                #expect(mirrored == written)
            } catch RouteRestore.Failure.unverified {
                #expect(clearTarget)
                #expect(mirrored == nil)
            }
            #expect(written?.outPathLength == 0x41)
        }
    }
}

extension RouteHistoryTests {
    @Test func expiredHistoryCannotRestoreButCurrentPathCanBeTested() async throws {
        let old = Date.now.addingTimeInterval(-91 * 86400)
        let path = try #require(OutboundPath(length: 0, bytes: Data()))
        let route = ContactRoute(id: UUID(), profile: "test", contactKey: key, network: network,
            path: path, successes: 1, failures: 0, lastSuccess: old, lastAttempt: old)
        let contact = PersistedContact(id: "test", deviceProfileID: "test", publicKeyHex: key.hexString,
            typeRawValue: 2, flagsRawValue: 0, advertisedName: "Relay", lastAdvertisement: old,
            lastModified: old, latitude: 0, longitude: 0, outPathLength: 0, outPathHex: "")
        do {
            try await RouteRestore.apply(route, profile: "test", key: key, currentNetwork: { network },
                read: { Issue.record("Expired history reached the radio"); return nil },
                write: { _ in Issue.record("Expired history was applied") },
                mirror: { _ in Issue.record("Unexpected mirror") })
            Issue.record("Expired history was accepted")
        } catch RouteRestore.Failure.incompatible {}
        let target = try #require(RouteProbe.Target(contact, network: network))
        #expect(target.matches(contact))
        #expect(target.path == route.path)
        #expect(RouteProbe.Target(contact, network: nil) == nil)
        contact.outPathLength = 255
        #expect(!target.matches(contact))
        let flood = try #require(RouteProbe.Target(contact, network: network))
        #expect(flood.matches(contact))
        contact.outPathLength = 1
        #expect(RouteProbe.Target(contact, network: network) == nil)
        #expect(!flood.matches(contact))
        contact.outPathHex = "ab"
        let relay = try #require(RouteProbe.Target(contact, network: network))
        contact.outPathHex = "cd"
        #expect(!relay.matches(contact))
        contact.outPathHex = "ab"
        contact.deviceProfileID = "other"
        #expect(!relay.matches(contact))
        contact.deviceProfileID = "test"
        contact.publicKeyHex = Data(repeating: 42, count: 32).hexString
        #expect(!relay.matches(contact))
    }
}

extension RouteHistoryTests {
    @Test func unreadableHistorySurvivesObservationsAndScopedClears() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let damaged = Data("[{".utf8)
        let path = try #require(OutboundPath(length: 0, bytes: Data()))
        for clearing in [false, true] {
            try damaged.write(to: url)
            let store = RouteHistory(file: url)
            #expect(store.error != nil)
            if clearing {
                store.clear(profile: "one")
            } else {
                let result = store.record(profile: "one", contact: key, network: network,
                                          path: path, origin: nil, success: true)
                #expect(result == .saveFailed)
            }
            #expect(try Data(contentsOf: url) == damaged)
            #expect(store.error != nil)
            #expect(store.routes.isEmpty)
        }
    }
}

extension RouteHistoryTests {
    @Test func retryLoadsRecoveredHistoryBeforeAnyNewWrites() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let path = try #require(OutboundPath(length: 0, bytes: Data()))
        let original = RouteHistory(file: url)
        #expect(!original.loadFailed)
        original.record(profile: "first", contact: key, network: network, path: path, origin: nil, success: true)
        let previous = try Data(contentsOf: url)
        try Data("[{".utf8).write(to: url)
        let store = RouteHistory(file: url)
        store.retryLoading()
        #expect(store.loadFailed)
        try previous.write(to: url)
        store.retryLoading()
        #expect(!store.loadFailed && store.error == nil)
        #expect(store.routes.first?.id == original.routes.first?.id)
        store.record(profile: "second", contact: key, network: network, path: path, origin: nil, success: true)
        let reopened = RouteHistory(file: url)
        #expect(reopened.routes.map(\.profile) == ["second", "first"])
    }
}

extension RouteHistoryTests {
    @Test func failedClearCanBeRetriedWithoutLosingOtherProfiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.json")
        let saved = directory.appendingPathComponent("previous.json")
        let path = try #require(OutboundPath(length: 0, bytes: Data()))
        let store = RouteHistory(file: file)
        for profile in ["one", "two"] {
            store.record(profile: profile, contact: key, network: network, path: path, origin: nil, success: true)
        }
        let first = store.beginOperation(profile: "one", contact: key)
        let second = store.beginOperation(profile: "two", contact: key)
        // A directory at the target path forces atomic replacement to fail.
        try FileManager.default.moveItem(at: file, to: saved)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.clear(profile: "one")
        #expect(!first.isValid && second.isValid)
        #expect(store.hasUnsavedChanges && !store.loadFailed)
        #expect(store.routes.map(\.profile) == ["two"])
        store.retryLoading()
        #expect(store.routes.map(\.profile) == ["two"])
        store.retrySaving()
        #expect(store.hasUnsavedChanges)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: saved, to: file)
        #expect(RouteHistory(file: file).routes.count == 2)
        store.retrySaving()
        #expect(!store.hasUnsavedChanges && store.error == nil)
        let reloaded = RouteHistory(file: file)
        #expect(reloaded.routes.map(\.profile) == ["two"])
        #expect(reloaded.routes.first?.id == store.routes.first?.id)
    }

    @Test func retrySavingCannotReplaceUnreadableHistory() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = Data("bad history".utf8)
        try bytes.write(to: file)
        let store = RouteHistory(file: file)
        store.retrySaving()
        #expect(store.loadFailed && !store.hasUnsavedChanges)
        #expect(try Data(contentsOf: file) == bytes)
    }
}

extension RouteHistoryTests {
    @Test func cachedLocationRequiresContinuousPermission() throws {
        let now = Date()
        let old = CLLocation(coordinate: .init(latitude: 35, longitude: -84), altitude: 0,
                             horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: now)
        var cache = LocationFixCache(authorized: true)
        cache.receive([old], now: now)
        #expect(cache.fix != nil)
        let revision = cache.authorizationRevision
        cache.setAuthorized(false, now: now)
        #expect(cache.fix == nil && cache.authorizationRevision != revision)
        cache.receive([old], now: now)
        #expect(cache.fix == nil)
        let later = now.addingTimeInterval(1)
        cache.setAuthorized(true, now: later)
        cache.receive([old], now: later)
        #expect(cache.fix == nil)
        let fresh = CLLocation(coordinate: old.coordinate, altitude: 0, horizontalAccuracy: 5,
                               verticalAccuracy: 5, timestamp: later)
        cache.receive([fresh], now: later)
        cache.setAuthorized(true, now: later)
        #expect(cache.fix?.timestamp == later)
    }

    @Test func locationCallbacksKeepNewestValidFixAndBestAccuracyOnTies() {
        let now = Date()
        func fix(_ seconds: Double, _ accuracy: Double, lat: Double = 35) -> CLLocation {
            CLLocation(coordinate: .init(latitude: lat, longitude: -84), altitude: 0,
                       horizontalAccuracy: accuracy, verticalAccuracy: 10, timestamp: now.addingTimeInterval(seconds))
        }
        var cache = LocationFixCache(authorized: true)
        cache.receive([fix(-5, 20), fix(-3, 10), fix(-4, 1), fix(-2, -1)], now: now)
        cache.receive([fix(-3, 100), fix(0, 2, lat: 91), fix(60, 10)], now: now)
        #expect(cache.fix?.timestamp == now.addingTimeInterval(-3))
        #expect(cache.fix?.horizontalAccuracy == 10)
        cache.receive([fix(-3, 2)], now: now)
        #expect(cache.fix?.horizontalAccuracy == 2)
        cache.receive([fix(0, 300)], now: now)
        #expect(cache.fix?.horizontalAccuracy == 300)
    }
}

extension RouteHistoryTests {
    @Test func permissionChangesWhileWaitingForARouteReply() throws {
        let now = Date()
        let point = try #require(RouteOrigin(.init(latitude: 35, longitude: -84), accuracy: 15, timestamp: now))
        var cache = LocationFixCache(authorized: true)
        let captured = CapturedRouteOrigin(point: point, authorizationRevision: cache.authorizationRevision)
        func decision(_ success: Bool) -> CapturedRouteOrigin.Decision {
            captured.resolve(authorized: cache.authorized, revision: cache.authorizationRevision, success: success)
        }
        #expect(decision(true) == .record(point))
        #expect(decision(false) == .record(point))
        #expect(captured.resolve(authorized: false, revision: cache.authorizationRevision, success: true) == .record(nil))
        cache.setAuthorized(false, now: now)
        #expect(decision(true) == .record(nil))
        #expect(decision(false) == .skipTimeout)
        cache.setAuthorized(true, now: now.addingTimeInterval(5))
        #expect(decision(true) == .record(nil))
        #expect(decision(false) == .skipTimeout)
        let fresh = CapturedRouteOrigin(point: point, authorizationRevision: cache.authorizationRevision)
        #expect(fresh.resolve(authorized: true, revision: cache.authorizationRevision, success: true) == .record(point))
    }
}

extension RouteHistoryTests {
    @Test func discoveryAndRouteProfilesShareOneRefreshLifetime() {
        var demand = OriginRefreshDemand()
        let transitions = [
            demand.stop("closed"),
            demand.start("discovery"), demand.start("discovery"),
            demand.start("radio-a"), demand.start("radio-b"),
            demand.stop("discovery"), demand.stop("discovery"),
            demand.stop("radio-a"), demand.stop("radio-b"),
            demand.start("radio-a"), demand.start("discovery"),
            demand.stop("radio-a"), demand.stop("discovery")
        ]
        // Only the first registration and last removal change task state.
        #expect(transitions.indices.filter { transitions[$0] } == [1, 8, 9, 12])
    }

    @Test func discoveryFixAgeAndAccuracyBoundaries() {
        let now = Date()
        let point = CLLocationCoordinate2D(latitude: 35, longitude: -84)
        func sample(age: Double, accuracy: Double) -> RouteOrigin? {
            RouteOrigin(point, accuracy: accuracy, timestamp: now.addingTimeInterval(-age), now: now)
        }
        #expect(sample(age: 120, accuracy: 200) != nil)
        #expect(sample(age: 120.1, accuracy: 200) == nil)
        #expect(sample(age: 10, accuracy: 200.1) == nil)
        #expect(sample(age: -5, accuracy: 0) != nil)
        #expect(sample(age: -5.1, accuracy: 0) == nil)
        #expect(sample(age: 0, accuracy: .nan) == nil)
    }
}

extension RouteHistoryTests {
    @Test func overlappingOriginsUseNearestRecordRegardlessOfRecency() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["test"], forKey: "routeOriginProfiles")
        let store = RouteHistory(file: nil, defaults: defaults)
        let path = try #require(OutboundPath(length: 0, bytes: Data()))
        let now = Date()
        func point(_ latitude: Double) throws -> RouteOrigin {
            try #require(RouteOrigin(.init(latitude: latitude, longitude: -84), accuracy: 10, timestamp: now))
        }
        func record(_ origin: RouteOrigin, success: Bool) {
            store.record(profile: "test", contact: key, network: network, path: path,
                         origin: origin, success: success)
        }
        // About 556 m apart. Both samples are within 400 m of both sites.
        let south = try point(35)
        let north = try point(35.005)
        record(south, success: true)
        record(north, success: true)
        record(try point(35.002), success: false)
        #expect(store.routes.first?.origin == south)
        #expect(store.routes.first?.failures == 1)
        record(try point(35.003), success: true)
        #expect(store.routes.count == 2)
        let northRow = try #require(store.routes.first { $0.origin == north })
        let southRow = try #require(store.routes.first { $0.origin == south })
        #expect(northRow.successes == 2 && northRow.failures == 0)
        #expect(southRow.successes == 1 && southRow.failures == 1)
    }
}

extension RouteHistoryTests {
    @Test func recommendationExplainsTheStrongestAdvantage() throws {
        let now = Date()
        let here = try #require(RouteOrigin(.init(latitude: 35, longitude: -84), accuracy: 10, timestamp: now))
        let far = try #require(RouteOrigin(.init(latitude: 36, longitude: -84), accuracy: 10, timestamp: now))
        func row(_ hops: [UInt8], _ origin: RouteOrigin? = nil, days: Double = 0,
                 successes: Int = 3, failures: Int = 0) throws -> ContactRoute {
            let path = try #require(OutboundPath(length: UInt8(hops.count), bytes: Data(hops)))
            return ContactRoute(id: UUID(), profile: "test", contactKey: key, network: network,
                path: path, origin: origin, successes: successes, failures: failures,
                lastSuccess: now.addingTimeInterval(-days * 86400), lastAttempt: now)
        }
        let home = try row([1], here)
        let distant = try row([2], far, successes: 5)
        let nearby = try #require(RouteRecommendation(eligible: [distant, home], here: here, now: now))
        #expect(nearby.route.id == home.id && nearby.reason == .proximity)
        let offline = try #require(RouteRecommendation(eligible: [distant, home], here: nil, now: now))
        #expect(offline.route.id == distant.id && offline.reason == .reliability)
        let other = try row([2])
        let older = try row([2], days: 14)
        let direct = try row([])
        let expired = try row([3], days: 91)
        let duplicate = try row([1], far)
        let weak = try row([4], successes: 1)
        #expect(RouteRecommendation(eligible: [other, home], here: here, now: now)?.reason == .availableOrigin)
        #expect(RouteRecommendation(eligible: [home, older], here: nil, now: now)?.reason == .freshness)
        #expect(RouteRecommendation(eligible: [home, direct], here: nil, now: now)?.reason == .fewerHops)
        #expect(RouteRecommendation(eligible: [home, other], here: nil, now: now)?.reason == .tied)
        #expect(RouteRecommendation(eligible: [home, duplicate, expired], here: here, now: now)?.reason == .onlyPath)
        #expect(RouteRecommendation(eligible: [weak], here: nil, now: now)?.limitedEvidence == true)
        #expect(RouteRecommendation(eligible: [expired], here: nil, now: now) == nil)
        let comparison = try #require(RouteRecommendation(eligible: [home, duplicate, older], here: nil, now: now))
        #expect(comparison.alternative?.id == older.id)
        let score = try #require(direct.score(from: nil, now: now))
        #expect(abs(score - 0.61) < 0.000001)
    }
}

#if DEBUG
extension RouteHistoryTests {
    @Test func simulatedRecommendationChangesWithoutSwitchingPaths() throws {
        let mesh = SimulatedMesh()
        let initial = try #require(mesh.recommendation)
        #expect(initial.route.path.hops == ["a1"])
        #expect(initial.reason == .freshness)
        mesh.site = .south
        let changed = try #require(mesh.recommendation)
        #expect(changed.route.path.hops == ["b2"])
        #expect(mesh.selection == initial.route.id)
        #expect(mesh.active.isFloodPath)
        mesh.site = .unavailable
        let offline = try #require(mesh.recommendation)
        #expect(offline.reason == .reliability)
        #expect(offline.route.path.hops == ["b2"])
        #expect(mesh.active.isFloodPath)
    }
}
#endif

extension RouteHistoryTests {
    @Test func openHistoryRefreshesAtSuccessAndExpiry() throws {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let end = start.addingTimeInterval(90 * 86_400)
        let path = try #require(OutboundPath(length: 0, bytes: Data()))
        let row = ContactRoute(id: UUID(), profile: "test", contactKey: key, network: network,
                               path: path, successes: 8, failures: 1, lastSuccess: start, lastAttempt: end)
        #expect(ContactRoute.eligibilityChanges(for: []).isEmpty)
        let changes = ContactRoute.eligibilityChanges(for: [row, row])
        #expect(changes == [start, end.addingTimeInterval(1)])
        #expect(!row.canRestore(on: network, now: start.addingTimeInterval(-1)))
        #expect(row.canRestore(on: network, now: start))
        #expect(!row.canRestore(on: nil, now: start))
        #expect(row.canRestore(on: network, now: end))
        #expect(!row.canRestore(on: network, now: end.addingTimeInterval(0.01)))
        #expect(RouteRecommendation(eligible: [row], here: nil, now: end)?.route.id == row.id)
        #expect(RouteRecommendation(eligible: [row], here: nil, now: end.addingTimeInterval(1)) == nil)
    }

    @Test func expiringWinnerFallsBackWithoutExtendingFromTimeout() throws {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let oldest = now.addingTimeInterval(-90 * 86_400)
        let direct = try #require(OutboundPath(length: 0, bytes: Data()))
        let relay = try #require(OutboundPath(length: 1, bytes: Data([0xAA])))
        let winner = ContactRoute(id: UUID(), profile: "test", contactKey: key, network: network,
                                  path: direct, successes: 100, failures: 1, lastSuccess: oldest, lastAttempt: now)
        let fallback = ContactRoute(id: UUID(), profile: "test", contactKey: key, network: network,
                                    path: relay, successes: 1, failures: 4, lastSuccess: now, lastAttempt: now)
        let rows = [fallback, winner]
        let changes = ContactRoute.eligibilityChanges(for: rows)
        let next = try #require(changes.first { $0 > now })
        #expect(next == now.addingTimeInterval(1))
        #expect(RouteRecommendation(eligible: rows, here: nil, now: now)?.route.id == winner.id)
        let suggestion = try #require(RouteRecommendation(eligible: rows, here: nil, now: next))
        #expect(suggestion.route.id == fallback.id)
        #expect(suggestion.reason == .onlyPath)
        #expect(!winner.canRestore(on: network, now: next))
        #expect(fallback.canRestore(on: network, now: next))
    }
}

extension RouteHistoryTests {
    @Test(arguments: [false, true])
    func expiryDuringContactRead(readback: Bool) async throws {
        let expiry = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let start = expiry.addingTimeInterval(-90 * 86_400)
        let path = try #require(OutboundPath(length: 0, bytes: Data()))
        let route = ContactRoute(id: UUID(), profile: "test", contactKey: key, network: network,
                                 path: path, successes: 1, failures: 0, lastSuccess: start, lastAttempt: start)
        let source = MeshContact(id: key.hexString, publicKey: key, type: .repeater, flags: [],
            outPathLength: 1, outPath: Data([0xAA]), advertisedName: "Relay", lastAdvertisement: start,
            latitude: 0, longitude: 0, lastModified: start)
        var time = expiry
        var written: MeshContact?
        var reads = 0
        do {
            try await RouteRestore.apply(route, profile: "test", key: key, now: { time },
                currentNetwork: { network }, read: {
                    reads += 1
                    if !readback || reads == 2 { time = expiry.addingTimeInterval(1) }
                    return written ?? source
                }, write: { written = $0 }, mirror: { _ in Issue.record("Expired result was mirrored") })
            Issue.record("Restore succeeded after expiry")
        } catch RouteRestore.Failure.incompatible {
            #expect(!readback)
        } catch RouteRestore.Failure.unverified {
            #expect(readback)
        }
        #expect(reads == (readback ? 2 : 1))
        #expect((written != nil) == readback)
    }
}

extension RouteHistoryTests {
    @Test(arguments: [true, false])
    func directProbeRequiresReadback(replied: Bool) async throws {
        let path = try #require(OutboundPath(length: 0, bytes: Data()))
        let probe = RouteProbe.status(.repeater)
        let store = RouteHistory(file: nil)
        let profile = "readback-test"
        store.record(profile: profile, contact: key, network: network, path: path, origin: nil, success: true)
        let same = MeshContact(id: key.hexString, publicKey: key, type: .repeater, flags: [],
            outPathLength: 0, outPath: Data(), advertisedName: "Relay", lastAdvertisement: .now,
            latitude: 0, longitude: 0, lastModified: .now)
        let changed = MeshContact(id: key.hexString, publicKey: key, type: .repeater, flags: [],
            outPathLength: 1, outPath: Data([0xAA]), advertisedName: "Relay", lastAdvertisement: .now,
            latitude: 0, longitude: 0, lastModified: .now)
        enum Scenario: CaseIterable {
            case disconnected, invalidated, missing, readTimeout, changedRadio, changedMirror, floodTarget, verified
        }
        for scenario in Scenario.allCases {
            var valid = scenario != .disconnected
            var reads = 0
            var notes = [String]()
            var finishes = 0
            let result = await probe.finishTest(replied: replied, elapsed: 1.25, sent: .direct,
                key: key, expected: scenario == .floodTarget ? nil : path, current: { valid },
                targetMatches: { scenario != .changedMirror }, read: {
                    reads += 1
                    switch scenario {
                    case .invalidated: valid = false
                    case .missing: return nil
                    case .readTimeout: throw MeshCoreError.timeout
                    case .changedRadio: return changed
                    default: break
                    }
                    return same
                }, note: { notes.append($0) }, finish: { success, kind in
                    finishes += 1
                    #expect(kind == .direct)
                    #expect(success == replied)
                    store.record(profile: profile, contact: key, network: network, path: path,
                                 origin: nil, success: success)
                })
            #expect(reads == (scenario == .disconnected ? 0 : 1))
            #expect(finishes == (scenario == .verified ? 1 : 0))
            if !valid {
                #expect(result.contains("discarded"))
                #expect(notes.isEmpty)
            } else {
                #expect(result.contains(replied ? "Reply received" : "No reply"))
                #expect(notes.count == (scenario == .verified ? 0 : 1))
                #expect(result.contains("unverified") == (scenario != .verified))
            }
            let row = try #require(store.routes.first)
            #expect(row.successes == (replied && scenario == .verified ? 2 : 1))
            #expect(row.failures == (!replied && scenario == .verified ? 1 : 0))
        }
    }

    @Test func nonDirectProbeKeepsDiscoverySeparate() async {
        for kind in [BinaryRouteEvidence.Kind.flood, .mixed, .unknown] {
            for replied in [true, false] {
                var decision: RouteDecision?
                _ = await RouteProbe.telemetry.finishTest(replied: replied, elapsed: 0.75, sent: kind,
                    key: key, expected: nil, current: { true }, targetMatches: { false },
                    read: { Issue.record("Unexpected direct readback"); return nil },
                    note: { _ in Issue.record("Unexpected verification warning") },
                    finish: { success, sent in
                        decision = RouteDecision.decide(sent: sent, before: nil, after: nil, success: success)
                    })
                #expect(decision == (replied && kind != .unknown ? .refresh : .skip))
            }
        }
    }
}
