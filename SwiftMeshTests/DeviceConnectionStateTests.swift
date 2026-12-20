//
//  DeviceConnectionStateTests.swift
//  SwiftMeshTests
//
//  The connection state machine: backoff schedule, which errors stop
//  auto-reconnect for pairing recovery, and that connect/disconnect drive
//  the observable state the UI shows.
//

import Testing
import Foundation
import MeshCore
@testable import SwiftMesh

@Suite("DeviceConnection backoff and pairing errors")
@MainActor
struct DeviceConnectionPolicyTests {
    @Test("backoff doubles from 1 s and is capped")
    func backoffSchedule() {
        let schedule = (1...12).map { DeviceConnection.backoffSeconds(attempt: $0, maxSeconds: 300) }
        #expect(schedule == [1, 2, 4, 8, 16, 32, 64, 128, 256, 300, 300, 300])
    }

    @Test("a lower user cap applies from the first attempt it affects")
    func backoffRespectsUserCap() {
        #expect(DeviceConnection.backoffSeconds(attempt: 1, maxSeconds: 30) == 1)
        #expect(DeviceConnection.backoffSeconds(attempt: 6, maxSeconds: 30) == 30)
    }

    @Test("an out-of-range attempt number never shifts past the cap")
    func backoffOddInputs() {
        #expect(DeviceConnection.backoffSeconds(attempt: 0, maxSeconds: 300) == 1)
        #expect(DeviceConnection.backoffSeconds(attempt: 10_000, maxSeconds: 300) == 300)
    }

    @Test("only CoreBluetooth's 'peer removed pairing' error needs pairing recovery")
    func pairingRecoveryErrors() {
        let peerRemoved = NSError(domain: "CBErrorDomain", code: 14)
        #expect(DeviceConnection.isPairingRecoveryError(peerRemoved))
        #expect(DeviceConnection.isPairingRecoveryError(BLECentralError.connectFailed(peerRemoved)))
        let wrapped = NSError(domain: "Other", code: 1, userInfo: [NSUnderlyingErrorKey: peerRemoved])
        #expect(DeviceConnection.isPairingRecoveryError(wrapped))
    }

    @Test("ordinary connect failures keep auto-reconnect running")
    func ordinaryFailuresAreNotPairingErrors() {
        #expect(!DeviceConnection.isPairingRecoveryError(BLECentralError.connectFailed(nil)))
        #expect(!DeviceConnection.isPairingRecoveryError(BLECentralError.connectTimedOut))
        #expect(!DeviceConnection.isPairingRecoveryError(NSError(domain: "CBErrorDomain", code: 7)))
        #expect(!DeviceConnection.isPairingRecoveryError(BLECentralError.connectFailed(NSError(domain: "CBErrorDomain", code: 6))))
    }
}

/// Counts how many transports the connection asked for, which is how many
/// session attempts it made.
private final class TransportFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [MockTransport] = []

    func make() -> MockTransport {
        let transport = MockTransport()
        lock.lock(); made.append(transport); lock.unlock()
        return transport
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return made.count }
    var latest: MockTransport? { lock.lock(); defer { lock.unlock() }; return made.last }
}

@Suite("DeviceConnection state", .serialized)
@MainActor
struct DeviceConnectionStateTests {
    private func makeConnection(_ factory: TransportFactory) -> DeviceConnection {
        DeviceConnection(displayName: "Test", kind: .wifi(host: "127.0.0.1", port: 5000)) {
            factory.make()
        }
    }

    private func waitFor(_ description: String, timeout: Duration = .seconds(5), _ condition: () async -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record(Comment(rawValue: "Timed out: \(description)"))
    }

    @Test("connect reaches Connected once the handshake completes")
    func connectReachesConnected() async {
        let factory = TransportFactory()
        let connection = makeConnection(factory)
        connection.connect()

        await waitFor("transport should send appStart") {
            guard let transport = factory.latest else { return false }
            return await !transport.sentData.isEmpty
        }
        await factory.latest?.simulateReceive(SessionReadinessTests.makeSelfInfoPacket())
        await waitFor("state should become connected") { connection.state == .connected }
        #expect(connection.currentSession != nil)

        await connection.disconnect()
        #expect(connection.state == .disconnected)
    }

    @Test("an open link is not shown as Connected until the node answers")
    func openLinkWithoutHandshakeIsNotConnected() async {
        let factory = TransportFactory()
        let connection = makeConnection(factory)
        connection.connect()
        await waitFor("transport should send appStart") {
            guard let transport = factory.latest else { return false }
            return await !transport.sentData.isEmpty
        }
        // The mock transport is "connected" (link open) but nothing has
        // answered appStart, like a Wi-Fi profile pointed at the wrong port.
        try? await Task.sleep(for: .milliseconds(300))
        #expect(connection.state != .connected)

        await factory.latest?.simulateReceive(SessionReadinessTests.makeSelfInfoPacket())
        await waitFor("state should become connected once the node answers") { connection.state == .connected }

        await connection.disconnect()
    }

    @Test("a user disconnect mid-connect stays disconnected and never retries")
    func userDisconnectStopsRetries() async {
        let factory = TransportFactory()
        let connection = makeConnection(factory)
        connection.connect()
        await waitFor("first attempt should start") { factory.count == 1 }

        await connection.disconnect()
        #expect(connection.state == .disconnected)
        #expect(connection.currentSession == nil)

        // Longer than the first backoff step (1 s): a scheduled retry would
        // have built a second transport by now.
        try? await Task.sleep(for: .milliseconds(1_500))
        #expect(factory.count == 1)
        #expect(connection.state == .disconnected)
    }

    @Test("connect while already connected doesn't tear the session down")
    func connectWhenConnectedIsNoOp() async {
        let factory = TransportFactory()
        let connection = makeConnection(factory)
        connection.connect()
        await waitFor("transport should send appStart") {
            guard let transport = factory.latest else { return false }
            return await !transport.sentData.isEmpty
        }
        await factory.latest?.simulateReceive(SessionReadinessTests.makeSelfInfoPacket())
        await waitFor("state should become connected") { connection.state == .connected }
        let session = connection.currentSession

        connection.connect()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(factory.count == 1)
        #expect(connection.currentSession === session)

        await connection.disconnect()
    }
}
