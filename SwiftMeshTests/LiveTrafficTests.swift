//
//  LiveTrafficTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
import MeshCore
@testable import SwiftMesh

@Suite("LiveTraffic.segments")
@MainActor
struct LiveTrafficTests {
    private let receiver = TraceRoute.Point(latitude: 35, longitude: -84)
    private let repeaterA = TraceRoute.Point(latitude: 35.1, longitude: -84.1)
    private let repeaterB = TraceRoute.Point(latitude: 35.2, longitude: -84.2)
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func packet(
        route: RouteType = .flood,
        type: PayloadType = .groupText,
        path: [UInt8],
        payload: Data = Data([1, 2, 3]),
        age: TimeInterval = 0
    ) -> LiveTraffic.Packet {
        let data = ParsedRxLogData(
            snr: 5, rssi: -80, rawPayload: Data(),
            routeType: route, payloadType: type, payloadVersion: 0,
            payloadTypeBits: type.rawValue, transportCode: nil,
            pathLength: UInt8(path.count), pathNodes: path, packetPayload: payload
        )
        return LiveTraffic.Packet(receivedAt: now.addingTimeInterval(-age), data: data)
    }

    private func locate(_ hash: Data) -> TraceRoute.Point? {
        switch hash.first {
        case 0xAA: repeaterA
        case 0xBB: repeaterB
        default: nil
        }
    }

    @Test("flood path is drawn hop by hop to the receiving node")
    func floodPathChainsToReceiver() {
        let segments = LiveTraffic.segments(packets: [packet(path: [0xAA, 0xBB])], now: now, receiver: receiver, locate: locate)
        #expect(segments.map(\.start) == [repeaterA, repeaterB])
        #expect(segments.map(\.end) == [repeaterB, receiver])
        #expect(segments.allSatisfy { $0.kind == .message && $0.opacity == 1 })
    }

    @Test("unknown hops are skipped and the route joins the known ones")
    func unknownHopSkipped() {
        let segments = LiveTraffic.segments(packets: [packet(path: [0xAA, 0x01])], now: now, receiver: receiver, locate: locate)
        #expect(segments == [LiveTraffic.Segment(start: repeaterA, end: receiver, kind: .message, opacity: 1)])
    }

    @Test("direct-routed and expired packets are left out")
    func directAndExpiredIgnored() {
        let packets = [
            packet(route: .direct, path: [0xAA]),
            packet(path: [0xBB], age: LiveTraffic.fadeDuration + 1),
        ]
        #expect(LiveTraffic.segments(packets: packets, now: now, receiver: receiver, locate: locate).isEmpty)
    }

    @Test("adverts start at the advertising node")
    func advertStartsAtOrigin() {
        var key = Data([0xBB])
        key.append(Data(repeating: 0, count: 31))
        let segments = LiveTraffic.segments(
            packets: [packet(type: .advert, path: [0xAA], payload: key + Data(repeating: 9, count: 70))],
            now: now, receiver: receiver, locate: locate
        )
        #expect(segments.map(\.start) == [repeaterB, repeaterA])
        #expect(segments.first?.kind == .advert)
    }

    @Test("a repeated hop keeps its newest, brightest copy")
    func repeatedHopKeepsNewest() {
        let packets = [
            packet(path: [0xAA], age: LiveTraffic.fadeDuration / 2),
            packet(path: [0xAA], age: 0),
        ]
        let segments = LiveTraffic.segments(packets: packets, now: now, receiver: receiver, locate: locate)
        #expect(segments.count == 1)
        #expect(segments.first?.opacity == 1)
    }

    @Test("with fading on, lines fade out completely and are dropped")
    func linesFadeOut() {
        let half = LiveTraffic.segments(packets: [packet(path: [0xAA], age: LiveTraffic.fadeDuration / 2)],
                                        now: now, receiver: receiver, locate: locate)
        #expect(half.first.map { abs($0.opacity - 0.5) < 0.001 } == true)

        let gone = LiveTraffic.segments(packets: [packet(path: [0xAA], age: LiveTraffic.fadeDuration)],
                                        now: now, receiver: receiver, locate: locate)
        #expect(gone.isEmpty)
    }

    @Test("with fading off, lines stay at full strength until retention passes")
    func noFadeKeepsLines() {
        let old = packet(path: [0xAA], age: LiveTraffic.fadeDuration * 10)
        let kept = LiveTraffic.segments(packets: [old], now: now, receiver: receiver, fadeAfter: nil, locate: locate)
        #expect(kept.first?.opacity == 1)

        let expired = packet(path: [0xAA], age: LiveTraffic.retention + 1)
        #expect(LiveTraffic.segments(packets: [expired], now: now, receiver: receiver, fadeAfter: nil, locate: locate).isEmpty)
    }

    @Test("two-byte path hashes are split into two-byte hops")
    func multiByteHops() {
        let twoByte = ParsedRxLogData(
            snr: nil, rssi: nil, rawPayload: Data(), routeType: .flood, payloadType: .groupText,
            payloadVersion: 0, payloadTypeBits: 0, transportCode: nil,
            pathLength: encodePathLen(hashSize: 2, hopCount: 2), pathNodes: [0xAA, 0x10, 0xBB, 0x20], packetPayload: Data()
        )
        #expect(LiveTraffic.hops(of: twoByte) == [Data([0xAA, 0x10]), Data([0xBB, 0x20])])
    }

    @Test("flights trace each new packet's whole path, oldest first")
    func flightsFollowWholePath() {
        let packets = [
            packet(path: [0xAA, 0xBB], age: 20),
            packet(type: .advert, path: [0xAA, 0xBB], age: 2),
            packet(path: [0xBB, 0xBB], age: 1),
            packet(route: .direct, path: [0xAA]),
            packet(path: [0x01]),
        ]
        let flights = LiveTraffic.flights(packets: packets, after: now.addingTimeInterval(-10), receiver: receiver, locate: locate)
        #expect(flights.map(\.points) == [[repeaterA, repeaterB, receiver], [repeaterB, receiver]])
        #expect(flights.map(\.kind) == [.advert, .message])
    }
}
