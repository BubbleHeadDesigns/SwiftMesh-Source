//
//  WatchConnectivityServiceTests.swift
//  SwiftMeshTests
//
//  WatchConnectivityService is iOS-only — see its own doc comment for why
//  (no BLE/serial companion story on watchOS or macOS) — so these tests
//  only compile/run there.
//

#if os(iOS)
import Testing
@testable import SwiftMesh

@Suite("WatchConnectivityService thread-key parsing")
struct WatchConnectivityServiceTests {
    @Test("splits a thread key into its profile ID and thread ID halves")
    func parsesThreadKey() {
        let parsed = WatchConnectivityService.parse(threadKey: "ble:9F2A|direct:abcd1234")
        #expect(parsed?.profileID == "ble:9F2A")
        #expect(parsed?.threadID == "direct:abcd1234")
    }

    @Test("a profile ID containing its own colons (e.g. a wifi:host:port key) still splits correctly on the pipe")
    func parsesThreadKeyWithColonsInProfileID() {
        let parsed = WatchConnectivityService.parse(threadKey: "wifi:192.168.1.5:5000|channel:2")
        #expect(parsed?.profileID == "wifi:192.168.1.5:5000")
        #expect(parsed?.threadID == "channel:2")
    }

    @Test("a thread key with no pipe separator fails to parse")
    func parseFailsWithoutSeparator() {
        #expect(WatchConnectivityService.parse(threadKey: "ble:9F2Adirect:abcd") == nil)
    }

    @Test("recognizes a direct-message thread ID and extracts the peer public key hex")
    func targetForDirectThread() {
        #expect(WatchConnectivityService.target(for: "direct:abcd1234") == .direct("abcd1234"))
    }

    @Test("recognizes a channel thread ID and extracts the numeric index")
    func targetForChannelThread() {
        #expect(WatchConnectivityService.target(for: "channel:7") == .channel(7))
    }

    @Test("a room thread ID is unknown — Room Server isn't reachable from the Watch yet")
    func targetForRoomThreadIsUnknown() {
        #expect(WatchConnectivityService.target(for: "room:abcd1234") == .unknown)
    }

    @Test("a channel thread ID with a non-numeric or out-of-range index is unknown")
    func targetForMalformedChannelIsUnknown() {
        #expect(WatchConnectivityService.target(for: "channel:not-a-number") == .unknown)
        #expect(WatchConnectivityService.target(for: "channel:999") == .unknown) // > UInt8.max
    }

    @Test("an unrecognized thread ID prefix is unknown")
    func targetForUnrecognizedPrefixIsUnknown() {
        #expect(WatchConnectivityService.target(for: "something-else:abcd") == .unknown)
    }
}
#endif

#if os(iOS)
extension WatchConnectivityServiceTests {
    @MainActor @Test("Watch ticks stop when unavailable and restart once on installation")
    func pushLifecycle() throws {
        let service = WatchConnectivityService()
        defer { service.updatePushLoop(available: false) }
        service.updatePushLoop(available: false)
        #expect(service.pushTask == nil)
        service.updatePushLoop(available: true)
        let first = try #require(service.pushTask)
        service.updatePushLoop(available: true)
        #expect(service.pushTask == first)
        service.updatePushLoop(available: false)
        #expect(first.isCancelled)
        #expect(service.pushTask == nil)
        service.updatePushLoop(available: true)
        let second = try #require(service.pushTask)
        #expect(!second.isCancelled)
        #expect(second != first)
    }
}
#endif
