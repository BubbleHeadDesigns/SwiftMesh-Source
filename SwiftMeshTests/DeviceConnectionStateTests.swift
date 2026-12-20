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
import SwiftData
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
    @Test("foreground polls the existing session for a missed channel push")
    func foregroundQueueRecovery() async throws {
        let factory = TransportFactory()
        let connection = await connectedMock(factory)
        let session = try #require(connection.currentSession)
        let transport = try #require(factory.latest)
        // Complete startup so the message poll never competes with a
        // synthetic device query left waiting for its five-second timeout.
        await waitFor("device query") { await transport.sentData.contains(PacketBuilder.deviceQuery()) }
        await transport.simulateReceive(Data([ResponseCode.deviceInfo.rawValue, 2]))
        await waitFor("battery query") { await transport.sentData.contains(PacketBuilder.getBattery()) }
        await transport.simulateReceive(Data([ResponseCode.battery.rawValue, 0x90, 0x0f]))
        await waitFor("battery reply") { connection.batteryInfo != nil }
        let messages = await session.reliableEvents(filter: .eventType { event in
            if case .channelMessageReceived = event { return true }
            return false
        })
        var received: [String] = []
        let reader = Task { @MainActor in
            for await event in messages {
                if case let .channelMessageReceived(message) = event { received.append(message.text) }
            }
        }
        defer { reader.cancel() }
        func polls() async -> Int {
            await transport.sentData.filter { $0 == PacketBuilder.getMessage() }.count
        }
        // No fetching before the app enables the reliable receiver.
        connection.resumeAfterBackground()
        try await Task.sleep(for: .milliseconds(60))
        #expect(await polls() == 0)
        await session.startAutoMessageFetching()
        await waitFor("initial queue poll") { await polls() == 1 }
        await transport.simulateReceive(Data([ResponseCode.noMoreMessages.rawValue]))
        try await Task.sleep(for: .milliseconds(60))
        // No messagesWaiting event. A foreground return must initiate the poll.
        connection.resumeAfterBackground()
        await waitFor("foreground queue poll") { await polls() == 2 }
        var data = Data([ResponseCode.channelMessageReceived.rawValue, 1, 0, 0, 1, 0, 0, 0])
        data.append(contentsOf: "Synthetic: queued".utf8)
        await transport.simulateReceive(data)
        await waitFor("queue drained") { await polls() == 3 }
        await transport.simulateReceive(Data([ResponseCode.noMoreMessages.rawValue]))
        await waitFor("queued message event") { !received.isEmpty }
        #expect(received == ["Synthetic: queued"])
        #expect(connection.currentSession === session)
        #expect(factory.count == 1)
        await connection.disconnect()
    }

    @Test("return skips a sleeping retry but never duplicates a handshake or revives a manual stop")
    func foregroundDuringBackoff() async {
        let factory = TransportFactory()
        let connection = await connectedMock(factory)
        await factory.latest?.disconnect()
        await waitFor("backoff") { connection.state == .reconnecting(attempt: 1) }
        connection.resumeAfterBackground()
        connection.resumeAfterBackground()
        await waitFor("expedited retry", timeout: .milliseconds(800)) { factory.count == 2 }
        #expect(connection.reconnectAttempt == 1)
        await answer(factory, attempt: 2)
        await waitFor("recovery") { connection.state == .connected }
        try? await Task.sleep(for: .milliseconds(1100))
        #expect(factory.count == 2)
        await connection.disconnect()
        connection.resumeAfterBackground()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(factory.count == 2)
        #expect(connection.state == .disconnected)
    }

    @Test("loss during appStart consumes one retry before the next session", arguments: [true, false])
    func handshakeLossCountsOnce(stopSession: Bool) async {
        let factory = TransportFactory()
        let connection = makeConnection(factory)
        var retries: [Int] = []
        connection.onConnectionStateChanged = { _, state in
            if case let .reconnecting(attempt) = state, factory.count == 1 { retries.append(attempt) }
        }
        connection.connect()
        await waitFor("initial appStart") {
            guard let transport = factory.latest else { return false }
            return await !transport.sentData.isEmpty
        }
        if stopSession { await connection.currentSession?.stop() } else { await factory.latest?.disconnect() }
        await answer(factory, attempt: 2)
        await waitFor("recovered handshake") { connection.state == .connected }
        #expect(retries == [1])
        #expect(factory.count == 2)
        await connection.disconnect()
    }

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

    private func connectedMock(_ factory: TransportFactory) async -> DeviceConnection {
        let connection = DeviceConnection(displayName: "Synthetic", kind: .bluetooth(deviceID: UUID())) {
            factory.make()
        }
        connection.connect()
        await answer(factory, attempt: 1)
        await waitFor("initial handshake") { connection.state == .connected }
        return connection
    }

    private func answer(_ factory: TransportFactory, attempt: Int) async {
        await waitFor("appStart for attempt") {
            guard factory.count >= attempt, let transport = factory.latest else { return false }
            return await !transport.sentData.isEmpty
        }
        await factory.latest?.simulateReceive(SessionReadinessTests.makeSelfInfoPacket())
    }

    @Test("a ready link cannot start a saved profile before it is selected")
    func inactiveLinkIsIgnored() async {
        let factory = TransportFactory()
        let connection = makeConnection(factory)
        connection.linkBecameAvailable()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(factory.count == 0)
        await connection.disconnect()
    }

    @Test("explicit disconnect publishes the stopped state exactly once")
    func explicitDisconnectUpdatesObservers() async {
        let factory = TransportFactory()
        let connection = await connectedMock(factory)
        var stopped = 0
        connection.onConnectionStateChanged = { _, state in
            if state == .disconnected { stopped += 1 }
        }
        await connection.disconnect()
        await connection.disconnect()
        connection.linkBecameAvailable()
        #expect(stopped == 1)
        #expect(connection.state == .disconnected)
        #expect(factory.count == 1)
    }

    @Test("returning BLE link preempts backoff without a second restart")
    func returnedLinkCancelsBackoff() async {
        let factory = TransportFactory()
        let connection = await connectedMock(factory)
        await factory.latest?.disconnect()
        await waitFor("waiting for retry") { connection.state == .reconnecting(attempt: 1) }
        var retryFired = false
        connection.onConnectionStateChanged = { _, state in
            if case .reconnecting = state { retryFired = true }
        }
        connection.linkBecameAvailable()
        connection.linkBecameAvailable()
        await answer(factory, attempt: 2)
        await waitFor("recovered handshake") { connection.state == .connected }
        try? await Task.sleep(for: .milliseconds(1200))
        #expect(!retryFired)
        #expect(factory.count == 2)
        #expect(connection.state == .connected)
        #expect(connection.reconnectAttempt == 0)
        await connection.disconnect()
    }

    @Test("a lost stream retries once and keeps the recovered session")
    func retryAfterStreamLoss() async {
        let factory = TransportFactory()
        let connection = await connectedMock(factory)
        let original = connection.currentSession
        await factory.latest?.disconnect()
        await waitFor("initial backoff") { connection.state == .reconnecting(attempt: 1) }
        await answer(factory, attempt: 2)
        await waitFor("reconnected") { connection.state == .connected }
        #expect(connection.currentSession !== original)
        #expect(factory.count == 2)
        #expect(connection.reconnectAttempt == 0)
        await connection.disconnect()
    }

    @Test("disconnect during backoff blocks both timer and late BLE events")
    func disconnectDuringBackoff() async {
        let factory = TransportFactory()
        let connection = await connectedMock(factory)
        await factory.latest?.disconnect()
        await waitFor("initial backoff") { connection.state == .reconnecting(attempt: 1) }
        await connection.disconnect()
        connection.linkBecameAvailable()
        try? await Task.sleep(for: .milliseconds(1200))
        #expect(factory.count == 1)
        #expect(connection.currentSession == nil)
        #expect(connection.reconnectAttempt == 0)
        #expect(connection.state == .disconnected)
    }

    @Test("a second profile ignores the previous radio's late return")
    func profileSwitchDuringOutage() async {
        let first = TransportFactory()
        let second = TransportFactory()
        let previous = await connectedMock(first)
        await first.latest?.disconnect()
        await waitFor("outage") { previous.state == .reconnecting(attempt: 1) }
        await previous.disconnect()
        let current = await connectedMock(second)
        let session = current.currentSession
        previous.linkBecameAvailable()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(previous.currentSession == nil)
        #expect(first.count == 1)
        #expect(current.currentSession === session)
        #expect(current.state == .connected)
        await current.disconnect()
    }

    @Test("restoration waits for profiles and honors a single selected radio")
    func restorationOrdering() {
        let selected = UUID()
        let other = UUID()
        #expect(BLERestorationPolicy.awaitingProfiles.accepts(other))
        #expect(BLERestorationPolicy.selected(selected).accepts(selected))
        #expect(!BLERestorationPolicy.selected(selected).accepts(other))
        #expect(!BLERestorationPolicy.selected(nil).accepts(selected))
    }
}

@Suite("BLE reply readiness")
struct BLENotificationStateTests {
    @Test("notification confirmation publishes once and cannot revive a retired link")
    func confirmOnce() {
        var state = BLENotificationState.waiting
        #expect(state.update(enabled: true, failed: false) == .publish)
        #expect(state == .ready)
        #expect(state.update(enabled: true, failed: false) == .ignore)
        #expect(state.update(enabled: false, failed: false) == .reject)
        #expect(state == .closed)
        #expect(state.update(enabled: true, failed: false) == .ignore)
    }

    @Test("disabled notifications and subscription errors both block appStart")
    func failedSubscription() {
        for (enabled, failed) in [(true, true), (false, false), (false, true)] {
            var state = BLENotificationState.waiting
            #expect(state.update(enabled: enabled, failed: failed) == .reject)
            #expect(state == .closed)
            #expect(state.update(enabled: true, failed: false) == .ignore)
        }
    }
}

@Suite("Radio service lifetime", .serialized)
@MainActor
struct ServiceLifetimeTests {
    @Test("discarding the service bundle releases both sides of room routing")
    func roomLifetime() throws {
        let store = try ModelContainer(for: DeviceProfile.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        weak var messaging: MessagingCenter?
        weak var admin: RepeaterAdminService?
        do {
            let services = DeviceServices(modelContext: store.mainContext)
            messaging = services.messaging
            admin = services.repeaterAdmin
            services.detach()
        }
        #expect(messaging == nil)
        #expect(admin == nil)
    }

    @Test("detaching diagnostics releases its stopped session")
    func sessionLifetime() async {
        let diagnostics = DiagnosticsService()
        weak var previous: MeshCoreSession?
        do {
            let session = MeshCoreSession(transport: MockTransport())
            previous = session
            diagnostics.attach(session: session, deviceProfileID: "synthetic-\(UUID())")
            await session.stop()
            diagnostics.detach()
        }
        for _ in 0..<50 where previous != nil { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(previous == nil)
        withExtendedLifetime(diagnostics) {}
    }

    @Test("a cancelled monitor cannot clear its replacement's running flag")
    func monitorRestart() async {
        let diagnostics = DiagnosticsService()
        diagnostics.startRadioMonitoring()
        diagnostics.stopRadioMonitoring()
        diagnostics.startRadioMonitoring()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(diagnostics.isMonitoringRadio)
        diagnostics.stopRadioMonitoring()
        #expect(!diagnostics.isMonitoringRadio)
    }
}

extension ServiceLifetimeTests {
    @Test("repeated explicit stops release sessions while the saved profile survives")
    func repeatedStops() async throws {
        let store = try ModelContainer(for: DeviceProfile.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let services = DeviceServices(modelContext: store.mainContext)
        let connection = DeviceConnection(displayName: "Synthetic", kind: .bluetooth(deviceID: UUID())) {
            MockTransport()
        }
        services.attachConnection(connection)
        connection.onNewSession = { session in
            services.nodeConfig.attach(session: session)
            services.diagnostics.attach(session: session, deviceProfileID: connection.profileID)
        }
        defer { connection.onNewSession = nil }
        for _ in 0..<12 {
            connection.connect()
            for _ in 0..<100 where connection.currentSession == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            weak var retired: MeshCoreSession?
            retired = connection.currentSession
            try #require(retired != nil)
            await connection.disconnect()
            for _ in 0..<100 where retired != nil { try await Task.sleep(for: .milliseconds(10)) }
            try #require(retired == nil)
            #expect(connection.state == .disconnected)
        }
    }
}

extension ServiceLifetimeTests {
    @Test("cancelling discovery during its window suppresses the second request")
    func cancelledDiscovery() async throws {
        let transport = MockTransport()
        let session = MeshCoreSession(transport: transport)
        let start = Task { try await session.start() }
        for _ in 0..<100 {
            if await !transport.sentData.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await transport.simulateReceive(SessionReadinessTests.makeSelfInfoPacket())
        try await start.value
        let diagnostics = DiagnosticsService()
        diagnostics.attach(session: session, deviceProfileID: "synthetic-\(UUID())")
        let scan = Task { await diagnostics.discoverNodes(window: 10) }
        for _ in 0..<100 {
            if await transport.sentData.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await transport.simulateReceive(Data([ResponseCode.ok.rawValue]))
        try await Task.sleep(for: .milliseconds(50))
        scan.cancel()
        await scan.value
        #expect(await transport.sentData.count == 2)
        #expect(!diagnostics.isDiscovering)
        #expect(diagnostics.lastError == nil)
        diagnostics.detach()
        await session.stop()
    }
}

extension DeviceConnectionStateTests {
    @Test("Reconnect drains multiple batches, ignores replayed room posts and hands off to foreground polling")
    func reconnectBacklog() async throws {
        let schema = Schema([PersistedMessage.self, MessageReaction.self, PersistedChannel.self, PersistedContact.self,
                             MutedPeer.self, ChannelSenderFilter.self, ChannelSenderWatch.self, ScheduledMessage.self,
                             MECPIncident.self, PersistedRxLogEntry.self])
        let store = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let context = store.mainContext
        let profile = "queue-test"
        let channel = PersistedChannel(deviceProfileID: profile, index: 1, name: "#test", secretHex: "")
        context.insert(channel)
        channel.notificationLevelRawValue = ConversationNotificationLevel.mute.rawValue
        let key = String(repeating: "11", count: 32)
        let room = PersistedContact(id: "room", deviceProfileID: profile, publicKeyHex: key,
                                    typeRawValue: ContactType.room.rawValue, flagsRawValue: 0, advertisedName: "Room",
                                    lastAdvertisement: .now, lastModified: .now, latitude: 0, longitude: 0,
                                    outPathLength: 0, outPathHex: "")
        context.insert(room)
        context.insert(MutedPeer(deviceProfileID: profile, peerPublicKeyHex: key))
        try context.save()
        let factory = TransportFactory()
        let connection = await connectedMock(factory)
        let session = try #require(connection.currentSession)
        let transport = try #require(factory.latest)
        await waitFor("device query") { await transport.sentData.contains(PacketBuilder.deviceQuery()) }
        await transport.simulateReceive(Data([ResponseCode.deviceInfo.rawValue, 2]))
        await waitFor("battery query") { await transport.sentData.contains(PacketBuilder.getBattery()) }
        await transport.simulateReceive(Data([ResponseCode.battery.rawValue, 0x90, 0x0f]))
        await waitFor("battery reply") { connection.batteryInfo != nil }
        let contact = try #require(room.meshContact)
        await session.seedContactCache([contact])
        let due = Date.now.addingTimeInterval(-10)
        context.insert(ScheduledMessage(deviceProfileID: profile, threadID: "room:" + key,
                                        text: "Due post", scheduledAt: due))
        context.insert(ScheduledMessage(deviceProfileID: profile, threadID: "direct:" + String(repeating: "33", count: 32),
                                        text: "Unresolved", scheduledAt: due))
        try context.save()
        let center = MessagingCenter(modelContext: context)
        center.attach(session: session, deviceProfileID: profile, selfName: "Receiver")
        defer { center.detach() }
        var polls = 0
        func reply(_ data: Data) async throws {
            polls += 1
            let expected = polls
            let deadline = ContinuousClock.now + .seconds(5)
            while await transport.sentData.filter({ $0 == PacketBuilder.getMessage() }).count < expected {
                try #require(ContinuousClock.now < deadline, "Missing queue request")
                try await Task.sleep(for: .milliseconds(5))
            }
            await transport.simulateReceive(data)
        }
        func channelFrame(_ i: Int) -> Data {
            // Sender times run backwards. Equal text at different times is legitimate.
            var data = Data([ResponseCode.channelMessageReceived.rawValue, 1, 0, 0, UInt8(240 - i), 0, 0, 0])
            data.append(contentsOf: "Synthetic: check \(i % 10)".utf8)
            return data
        }
        func post(_ author: UInt8) -> Data {
            var data = Data([ResponseCode.contactMessageReceived.rawValue])
            data.append(Data(repeating: 0x11, count: 6))
            data.append(contentsOf: [0, 2, 1, 0, 0, 0, author, 2, 3, 4])
            data.append(contentsOf: "Room post".utf8)
            return data
        }
        try await reply(post(1))
        try await reply(post(1))
        try await reply(post(2))
        for i in 0..<125 {
            try await reply(channelFrame(i))
            if i == 1 { try await reply(channelFrame(i)) }
        }
        try await reply(channelFrame(0))
        try await reply(post(1))
        let empty = Data([ResponseCode.noMoreMessages.rawValue])
        try await reply(empty)
        try await reply(empty)
        await waitFor("scheduled room post") {
            await transport.sentData.contains { $0.first == CommandCode.sendMessage.rawValue }
        }
        await transport.simulateReceive(Data([ResponseCode.messageSent.rawValue, 0, 1, 2, 3, 4, 0x88, 0x13, 0, 0]))
        await transport.simulateReceive(Data([ResponseCode.ack.rawValue, 1, 2, 3, 4]))
        let outgoing = FetchDescriptor<PersistedMessage>(predicate: #Predicate { $0.isOutgoing })
        await waitFor("persisted schedule acknowledgement") {
            (try? ModelContext(store).fetch(outgoing).first?.deliveryStatus) == .acknowledged
        }
        let sent = try ModelContext(store).fetch(outgoing)
        #expect(sent.count == 1 && sent.first?.expectedAckHex == "01020304")
        let pending = try ModelContext(store).fetch(FetchDescriptor<ScheduledMessage>())
        #expect(pending.map(\.text) == ["Unresolved"])
        let query = FetchDescriptor<PersistedMessage>(predicate: #Predicate { !$0.isOutgoing },
                                                       sortBy: [SortDescriptor(\.receivedAt)])
        let saved = try ModelContext(store).fetch(query)
        #expect(saved.filter { $0.kind == .room }.count == 2)
        #expect(saved.filter { $0.kind == .channel }.count == 125)
        #expect(saved.last?.text == "Synthetic: check 4")
        #expect(UnreadCounter.alertingUnreadCount(profileID: profile, modelContext: context) == 0)
        #expect(try UnreadCounter.markThreadRead(profileID: profile, threadID: "channel:1", in: context))
        connection.resumeAfterBackground()
        try await reply(channelFrame(124))
        try await reply(channelFrame(125))
        try await reply(empty)
        await waitFor("live handoff") { (try? ModelContext(store).fetchCount(query)) == 128 }
        let reopened = ModelContext(store)
        let rows = try reopened.fetch(query)
        #expect(rows.filter { $0.kind == .channel && !$0.isRead }.count == 1)
        #expect(rows.filter { $0.kind == .room && !$0.isRead }.count == 2)
        #expect(try UnreadCounter.latestVisible(profileID: profile, in: reopened)?.text == "Synthetic: check 5")
        await connection.disconnect()
    }
}

extension DeviceConnectionStateTests {
    @Test("Cancelled Shortcuts exit before polling the hub, radio or location")
    func shortcutCancellation() async {
        let task = Task { @MainActor in
            await #expect(throws: CancellationError.self) {
                _ = try await DeviceHub.waitForHub(timeout: .zero)
            }
            await #expect(throws: CancellationError.self) {
                _ = try await DeviceHub.waitForConnection(timeout: .zero)
            }
            #if canImport(AppIntents)
            await #expect(throws: CancellationError.self) {
                _ = try await MeshShortcutSupport.currentLocation(timeout: .zero)
            }
            #endif
        }
        task.cancel()
        await task.value
    }
}

extension ServiceLifetimeTests {
    @Test("Switching mock radio profiles releases retired connections and services after repeated stops")
    func repeatedProfileRelease() async throws {
        let store = try ModelContainer(for: DeviceProfile.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        for profile in 0..<8 {
            weak var oldConnection: DeviceConnection?
            weak var oldServices: DeviceServices?
            weak var oldDiagnostics: DiagnosticsService?
            do {
                let services = DeviceServices(modelContext: store.mainContext)
                let connection = DeviceConnection(displayName: "Lab \(profile)", kind: .bluetooth(deviceID: UUID())) {
                    MockTransport()
                }
                oldConnection = connection
                oldServices = services
                oldDiagnostics = services.diagnostics
                services.attachConnection(connection)
                let id = connection.profileID
                connection.onNewSession = { session in
                    services.nodeConfig.attach(session: session)
                    services.diagnostics.attach(session: session, deviceProfileID: id)
                }
                for _ in 0..<8 {
                    connection.connect()
                    for _ in 0..<100 where connection.currentSession == nil {
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    weak var session: MeshCoreSession?
                    session = connection.currentSession
                    try #require(session != nil)
                    await connection.disconnect()
                    for _ in 0..<100 where session != nil { try await Task.sleep(for: .milliseconds(10)) }
                    try #require(session == nil)
                }
                services.detach()
            }
            for _ in 0..<100 where oldConnection != nil || oldServices != nil || oldDiagnostics != nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(oldConnection == nil)
            try #require(oldServices == nil)
            try #require(oldDiagnostics == nil)
        }
    }
}
