//
//  MeshWideTrafficTests.swift
//  SwiftMeshTests
//
//  Show Mesh-Wide Traffic: the MQTT subscribe exchange, and reading other
//  observers' packet reports (and ignoring what isn't one).
//

import Foundation
import Testing
@testable import SwiftMesh

@Suite("Mesh-wide traffic")
struct MeshWideTrafficTests {
    private let observer = String(repeating: "AB", count: 32)

    @Test("SUBSCRIBE packet: header, packet id, topic, QoS 0")
    func subscribePacket() throws {
        let packet = try MQTTClient.makeSubscribePacket(packetID: 0x0102, topic: "a/b")
        #expect([UInt8](packet) == [0x82, 0x08, 0x01, 0x02, 0x00, 0x03, 0x61, 0x2F, 0x62, 0x00])
    }

    @Test("SUBACK: granted, refused (0x80) and malformed")
    func subAck() {
        #expect(MQTTClient.parseSubAck(Data([0x90, 0x03, 0x00, 0x07, 0x00]))! == (7, true))
        #expect(MQTTClient.parseSubAck(Data([0x90, 0x03, 0x00, 0x07, 0x80]))! == (7, false))
        #expect(MQTTClient.parseSubAck(Data([0x90, 0x02, 0x00])) == nil)
    }

    @Test("PUBLISH: topic and payload, at QoS 0 and QoS 1")
    func publish() throws {
        let qos0 = Data([0x30, 0x06, 0x00, 0x01, 0x74]) + Data("hey".utf8)
        let message0 = try #require(MQTTClient.parsePublish(qos0))
        #expect(message0.topic == "t")
        #expect(message0.payload == Data("hey".utf8))

        let qos1 = Data([0x32, 0x08, 0x00, 0x01, 0x74, 0x00, 0x09]) + Data("hey".utf8)
        #expect(try #require(MQTTClient.parsePublish(qos1)).payload == Data("hey".utf8))

        #expect(MQTTClient.parsePublish(Data([0x30, 0x02, 0x00, 0x09])) == nil)
    }

    @Test("An observer's packet report is decoded, with SNR and RSSI as strings or numbers")
    func observerReport() throws {
        let json = #"{"origin_id":"\#(observer)","type":"PACKET","direction":"rx","raw":"1502C2E201","SNR":"6","RSSI":-91}"#
        let packet = try #require(MeshWideTrafficService.parse(Data(json.utf8), receivedAt: .now))
        #expect(packet.observerKeyHex == observer.lowercased())
        #expect(packet.data.snr == 6)
        #expect(packet.data.rssi == -91)
        #expect(packet.data.pathNodes == [0xC2, 0xE2])
    }

    @MainActor
    @Test("A delayed observer batch replays from the first hop without resetting earlier packets")
    func delayedReplay() throws {
        let feed = MeshWideTrafficService()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let json = #"{"origin_id":"\#(observer)","raw":"1501C201"}"#
        let first = try #require(MeshWideTrafficService.parse(Data(json.utf8), receivedAt: start))
        let second = try #require(MeshWideTrafficService.parse(Data(json.utf8), receivedAt: start.addingTimeInterval(0.1)))
        feed.enqueue(first)
        feed.enqueue(second)
        #expect(feed.packets.count == 1)
        let publication = start.addingTimeInterval(1.1)
        feed.flush(at: publication)
        let packets = feed.packets.map(\.mapPacket)
        #expect(packets.map(\.receivedAt) == [start, second.receivedAt])
        #expect(packets.map(\.replayStart) == [start, publication])
        let receiver = TraceRoute.Point(latitude: 35, longitude: -84)
        let relay = TraceRoute.Point(latitude: 35.1, longitude: -84.1)
        var display = LiveTraffic.Display()
        display.add(packets: packets, now: publication, receiver: receiver, fade: false,
                    reduceMotion: false, observer: true) { _ in relay }
        #expect(display.segments.count == 1)
        #expect(display.flights.map(\.replayStart) == [publication])
        #expect(display.nextRefresh == publication.addingTimeInterval(LiveTraffic.hopDuration))
    }

    @MainActor
    @Test("Clearing removes queued observer reports and immediately accepts the next batch")
    func clearObserverTraffic() throws {
        let feed = MeshWideTrafficService()
        let json = #"{"origin_id":"\#(observer)","raw":"1501C201"}"#
        let start = Date(timeIntervalSince1970: 1_000_000)
        func report(_ offset: TimeInterval) throws -> MeshWideTrafficService.ObservedPacket {
            try #require(MeshWideTrafficService.parse(Data(json.utf8), receivedAt: start.addingTimeInterval(offset)))
        }
        feed.enqueue(try report(0))
        feed.enqueue(try report(0.1))
        #expect(feed.observerCount == 1)
        feed.clearTraffic()
        #expect(feed.observerCount == 0)
        #expect(feed.packets.isEmpty)
        let next = try report(0.2)
        feed.enqueue(next)
        #expect(feed.packets.map(\.receivedAt) == [next.receivedAt])
        feed.flush(at: start.addingTimeInterval(1.1))
        #expect(feed.packets.map(\.receivedAt) == [next.receivedAt])
        #expect(feed.observerCount == 1)
    }

    @Test("Status messages, transmitted packets and malformed reports are ignored")
    func ignored() {
        let status = #"{"origin_id":"\#(observer)","status":"online","type":"STATUS"}"#
        let tx = #"{"origin_id":"\#(observer)","type":"PACKET","direction":"tx","raw":"1502C2E201"}"#
        let badHex = #"{"origin_id":"\#(observer)","raw":"zz"}"#
        let shortKey = #"{"origin_id":"ABCD","raw":"1502C2E201"}"#
        for payload in [status, tx, badHex, shortKey, "not json"] {
            #expect(MeshWideTrafficService.parse(Data(payload.utf8), receivedAt: .now) == nil)
        }
    }

    @Test("Region codes from free text, and the topics they become")
    func regions() {
        #expect(MeshWideFeedSettings.regions(from: "bhm, JAN;dfw  bhm x12 TOOLONG") == ["BHM", "JAN", "DFW"])
        #expect(MeshWideFeedSettings.topics(for: []) == ["meshcore/+/+/packets"])
        #expect(MeshWideFeedSettings.topics(for: ["BHM"]) == ["meshcore/BHM/+/packets"])
    }

    /// Connects to Comchan's public feed with the app's own MQTT client.
    /// Off unless asked for: `TEST_RUNNER_LIVE_MESH_FEED=1 xcodebuild test …`
    @Test("The Comchan feed delivers packets the app can decode",
          .enabled(if: ProcessInfo.processInfo.environment["LIVE_MESH_FEED"] != nil))
    func liveComchan() async throws {
        let broker = MeshWideFeedSettings.comchan
        let client = MQTTClient()
        try await client.connect(host: broker.host, port: broker.port, useTLS: true, transport: .tcp,
                                 clientID: "swiftmesh-test-\(UUID().uuidString.prefix(6))",
                                 username: broker.username, password: broker.password, keepAliveSeconds: 60)
        let messages = await client.incomingMessages()
        #expect(try await client.subscribe(topic: "meshcore/+/+/packets"))
        var decoded = 0
        let deadline = Date.now.addingTimeInterval(20)
        for await message in messages {
            if MeshWideTrafficService.parse(message.payload, receivedAt: .now) != nil { decoded += 1 }
            if decoded >= 10 || Date.now > deadline { break }
        }
        await client.disconnect()
        print("Comchan: decoded \(decoded) packets")
        #expect(decoded >= 10)
    }
}

extension MeshWideTrafficTests {
    @Test("A cancelled map task leaves the observer feed idle")
    @MainActor func cancelledFeed() async {
        let feed = MeshWideTrafficService()
        let task = Task { @MainActor in
            await feed.run(publicKey: Data(repeating: 0, count: 32)) { _ in
                Issue.record("A cancelled feed requested a signature")
                return nil
            }
        }
        task.cancel()
        await task.value
        #expect(feed.status == .idle)
        #expect(feed.packets.isEmpty)
    }
}

extension MeshWideTrafficTests {
    @Test("Observer bursts retain the latest window in arrival order through multiple wraps")
    @MainActor func boundedBurst() throws {
        let feed = MeshWideTrafficService()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let limit = MeshWideTrafficService.capacity
        func report(_ i: Int, at time: Date) throws -> MeshWideTrafficService.ObservedPacket {
            let key = String(format: "%064llx", Int64(i))
            let json = #"{"origin_id":"\#(key)","raw":"1501C201"}"#
            return try #require(MeshWideTrafficService.parse(Data(json.utf8), receivedAt: time))
        }
        feed.enqueue(try report(0, at: start))
        let last = limit * 3 + 17
        for i in 1...last {
            feed.enqueue(try report(i, at: start.addingTimeInterval(Double(i) / 100_000)))
        }
        #expect(feed.pendingCount == limit)
        #expect(feed.packets.count == 1)
        feed.flush(at: start.addingTimeInterval(1))
        #expect(feed.pendingCount == 0)
        #expect(feed.observerCount == limit)
        let expected = ((last - limit + 1)...last).map { String(format: "%064llx", Int64($0)) }
        #expect(feed.packets.map(\.observerKeyHex) == expected)
        feed.enqueue(try report(last, at: start.addingTimeInterval(1.1)))
        feed.flush(at: start.addingTimeInterval(2))
        #expect(feed.observerCount == limit - 1)
        feed.enqueue(try report(1, at: start.addingTimeInterval(LiveTraffic.retention + 5)))
        #expect(feed.observerCount == 1)
        #expect(feed.packets.count == 1)
    }
}

extension MeshWideTrafficTests {
    @Test("Quiet feed expiry releases old observers without publishing pending reports")
    @MainActor func quietExpiry() throws {
        let feed = MeshWideTrafficService()
        let start = Date.now
        let json = #"{"origin_id":"\#(observer)","raw":"1501C201"}"#
        for offset in [0.0, 30, 30.25] {
            feed.enqueue(try #require(MeshWideTrafficService.parse(Data(json.utf8), receivedAt: start.addingTimeInterval(offset))))
        }
        feed.expireTraffic(at: start.addingTimeInterval(LiveTraffic.retention))
        #expect(feed.packets.map(\.receivedAt) == [start.addingTimeInterval(30)])
        #expect(feed.observerCount == 1)
        #expect(feed.pendingCount == 1)
        feed.expireTraffic(at: start.addingTimeInterval(LiveTraffic.retention + 31))
        #expect(feed.packets.isEmpty)
        #expect(feed.observerCount == 0)
        feed.clearTraffic()
        #expect(feed.pendingCount == 0)
    }
}
