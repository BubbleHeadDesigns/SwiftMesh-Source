//
//  SessionReadinessTests.swift
//  SwiftMeshTests
//
//  Regression coverage for the bug found live overnight (2026-09-11):
//  DeviceConnection.startSession() calls onNewSession — which every
//  per-device sync service's attach() hangs off of — BEFORE calling
//  session.start(). A service that fires its initial device request
//  immediately, instead of waiting for the session to actually connect,
//  sends it over a transport that isn't connected yet and a receive loop
//  that doesn't exist yet; on the real node this silently produced 0
//  contacts and a stale 8-channel table instead of the real 350
//  contacts / 25 channels. MeshCoreSession.waitUntilConnected()
//  (SwiftMesh/Support/SessionReadiness.swift) is the fix every sync
//  service now awaits before its first request. These tests exercise
//  that helper directly against a MockTransport, without needing real
//  hardware, so a future regression here fails a unit test instead of
//  needing another live-hardware debugging session to notice.
//

import Testing
import Foundation
import MeshCore
@testable import SwiftMesh

@Suite("MeshCoreSession.waitUntilConnected")
struct SessionReadinessTests {
    @Test("resolves once the session finishes its handshake, not before")
    func resolvesAfterHandshake() async throws {
        let transport = MockTransport()
        let session = MeshCoreSession(
            transport: transport,
            configuration: SessionConfiguration(defaultTimeout: 5, clientIdentifier: "SMTst")
        )

        // Mirrors the real race: start waiting for "connected" before the
        // session's own start() has been called at all — exactly what
        // every sync service's attach() does today.
        // Short timeout so a hang fails fast instead of after 120 s.
        let resolved = ResolvedFlag()
        let waiter = Task {
            try await session.waitUntilConnected(timeout: .seconds(5))
            resolved.set()
        }
        try? await Task.sleep(for: .milliseconds(50))
        // The waiter must still be pending: an implementation that
        // returned immediately would pass every other check here.
        #expect(!resolved.value, "waitUntilConnected returned before the session connected")
        // Nothing may have gone over the transport yet: the waiter must
        // suspend without side effects until start() runs. (The previous
        // `!waiter.isCancelled` check could never fail — nobody cancels it.)
        #expect(await transport.sentData.isEmpty, "waitUntilConnected must not send anything itself")

        let startTask = Task { try await session.start() }
        try await waitUntil("transport should send appStart before session starts") {
            await transport.sentData.count == 1
        }
        #expect(!resolved.value, "waitUntilConnected returned before the handshake reply")
        await transport.simulateReceive(Self.makeSelfInfoPacket())
        try await startTask.value

        // Now that the handshake has actually completed, the waiter must
        // resolve — this is the exact moment a service's initial fetch
        // needs to wait for before it's safe to fire.
        try await waiter.value
        #expect(resolved.value)

        await session.stop()
    }

    @Test("returns immediately if the session is already connected")
    func resolvesImmediatelyWhenAlreadyConnected() async throws {
        let transport = MockTransport()
        let session = MeshCoreSession(
            transport: transport,
            configuration: SessionConfiguration(defaultTimeout: 5, clientIdentifier: "SMTst")
        )
        let startTask = Task { try await session.start() }
        try await waitUntil("transport should send appStart before session starts") {
            await transport.sentData.count == 1
        }
        await transport.simulateReceive(Self.makeSelfInfoPacket())
        try await startTask.value

        // connectionState's AsyncStream yields the current state immediately
        // on subscription, so this must not hang waiting for a future change.
        try await session.waitUntilConnected()

        await session.stop()
    }

    static func makeSelfInfoPacket() -> Data {
        var payload = Data([ResponseCode.selfInfo.rawValue])
        payload.append(1) // adv type
        payload.append(UInt8(bitPattern: 22)) // tx power
        payload.append(UInt8(bitPattern: 22)) // max tx power
        payload.append(Data(repeating: 0x01, count: 32)) // pubkey
        payload.append(contentsOf: withUnsafeBytes(of: Int32(0).littleEndian) { Array($0) })  // lat
        payload.append(contentsOf: withUnsafeBytes(of: Int32(0).littleEndian) { Array($0) })  // lon
        payload.append(0) // multi acks
        payload.append(0) // adv loc policy
        payload.append(0) // telemetry mode
        payload.append(0) // manual add
        payload.append(contentsOf: withUnsafeBytes(of: UInt32(869_525).littleEndian) { Array($0) }) // freq
        payload.append(contentsOf: withUnsafeBytes(of: UInt32(250_000).littleEndian) { Array($0) }) // bw
        payload.append(11) // sf
        payload.append(5) // cr
        payload.append(contentsOf: "SMTst".utf8) // name
        return payload
    }
}

/// Small polling helper mirroring the package's own test convention
/// (MeshCoreTests/Session/GetMessageCoalescingTests.swift) — waits up to
/// ~1s for a condition to become true, failing the test with `message` if
/// it never does.
private func waitUntil(
    _ message: String,
    timeout: Duration = .seconds(1),
    _ condition: () async -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record(Comment(rawValue: message))
}

/// Records that an async waiter finished, readable from the test body.
private final class ResolvedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false

    var value: Bool {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    func set() {
        lock.lock(); stored = true; lock.unlock()
    }
}
