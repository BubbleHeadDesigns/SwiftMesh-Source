//
//  LiveTrafficTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
import CoreGraphics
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

    @Test("The dot reveals only the traveled portion and keeps previous hops")
    func progressiveTrace() {
        let points = [CGPoint.zero, CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 80)]
        let step = LiveTraffic.hopDuration
        for (elapsed, expected) in [(0.0, points[0]), (step / 2, CGPoint(x: 50, y: 0)),
                                    (step, points[1]), (1.5 * step, CGPoint(x: 100, y: 40)),
                                    (2 * step + 0.2, points[2])] {
            let frame = TrafficPacketAnimator.trace(points: points, elapsed: elapsed)
            #expect(abs(frame.position.x - expected.x) < 0.001)
            #expect(abs(frame.position.y - expected.y) < 0.001)
            #expect(frame.path.currentPoint == frame.position)
            #expect(frame.path.boundingBoxOfPath.maxX <= expected.x + 0.001)
            #expect(frame.path.boundingBoxOfPath.maxY <= expected.y + 0.001)
            #expect(frame.path.boundingBoxOfPath.minX == 0)
        }
    }

    @Test("Local and observer packets never draw a line ahead of an animated trace")
    func traceOnly() {
        for observer in [false, true] {
            for age in [0.0, 0.4, 1.2, 1.7, 2.1] {
                var display = LiveTraffic.Display()
                display.add(packets: [packet(path: [0xAA, 0xBB], age: age)], now: now,
                            receiver: receiver, fade: true, reduceMotion: false, observer: observer, locate: locate)
                #expect(display.segments.isEmpty)
                #expect(display.flights.count == (age < 2 ? 1 : 0))
                #expect((display.nextRefresh != nil) == (age < 2))
            }
        }
    }

    @Test("Retained lines appear only after arrival and expire on schedule")
    func retainedAfterArrival() {
        let packets = [packet(path: [0xAA, 0xBB, 0xBB])]
        func display(at age: TimeInterval) -> LiveTraffic.Display {
            var display = LiveTraffic.Display()
            display.add(packets: packets, now: now.addingTimeInterval(age), receiver: receiver,
                        fade: false, reduceMotion: false, locate: locate)
            return display
        }
        let moving = display(at: 1.5)
        #expect(moving.segments.isEmpty)
        #expect(moving.flights.count == 1)
        #expect(moving.nextRefresh == now.addingTimeInterval(1.6))
        let arrived = display(at: 1.6)
        #expect(arrived.flights.isEmpty)
        #expect(arrived.segments.map(\.end) == [repeaterB, receiver])
        #expect(arrived.nextRefresh == now.addingTimeInterval(LiveTraffic.retention))
        #expect(display(at: LiveTraffic.retention).segments.isEmpty)
    }

    @Test("Reduce Motion uses only stationary lines with observer attenuation")
    func staticTraffic() {
        var display = LiveTraffic.Display()
        display.add(packets: [packet(path: [0xAA])], now: now, receiver: receiver,
                    fade: true, reduceMotion: true, observer: true, locate: locate)
        #expect(display.flights.isEmpty)
        #expect(display.segments.map(\.opacity) == [0.6])
        #expect(display.nextRefresh == now.addingTimeInterval(0.5))
    }

    @Test("A long journey continues beyond ten seconds")
    func longJourney() {
        var display = LiveTraffic.Display()
        let hops = Array(repeating: [UInt8(0xAA), UInt8(0xBB)], count: 7).flatMap { $0 }
        display.add(packets: [packet(path: hops, age: 10.5)], now: now, receiver: receiver,
                    fade: true, reduceMotion: false, locate: locate)
        #expect(display.flights.first?.points.count == 15)
        #expect(display.segments.isEmpty)
    }

    @Test("Faded history skips relay lookups")
    func skipExpiredHistory() {
        var display = LiveTraffic.Display()
        display.add(packets: [packet(path: [0xAA], age: 60)], now: now, receiver: receiver,
                    fade: true, reduceMotion: false) { _ in
            Issue.record("Expired traffic should not trigger a lookup")
            return nil
        }
        #expect(display.nextRefresh == nil)
    }

    @Test("Clear splits a local RX batch without losing diagnostic records")
    func clearDuringBatch() {
        let diagnostics = DiagnosticsService()
        diagnostics.record(.rxLogData(packet(path: [0xAA]).data))
        diagnostics.detach()
        #expect(diagnostics.mapTraffic.count == 1)
        diagnostics.record(.rxLogData(packet(path: [0xAA]).data))
        diagnostics.clearRecentTraffic()
        #expect(diagnostics.mapTraffic.isEmpty)
        diagnostics.record(.rxLogData(packet(path: [0xBB]).data))
        diagnostics.detach()
        #expect(diagnostics.mapTraffic.map { $0.data.pathNodes } == [[0xBB]])
        #expect(diagnostics.rxLog.count == 3)
        #expect(diagnostics.rxPacketCount == 3)
        #expect(diagnostics.recentTraffic.count == 2)
    }

    @Test("Clearing diagnostics discards the pending map cutoff")
    func clearPendingDiagnostics() {
        let diagnostics = DiagnosticsService()
        diagnostics.record(.rxLogData(packet(path: [0xAA]).data))
        diagnostics.clearRecentTraffic()
        diagnostics.clearEventLog()
        diagnostics.record(.rxLogData(packet(path: [0xBB]).data))
        diagnostics.detach()
        #expect(diagnostics.mapTraffic.count == 1)
        #expect(diagnostics.rxLog.count == 1)
    }
}

extension LiveTrafficTests {
    @Test("Only a foreground map displaying heard nodes needs directory polling")
    func mapDemand() {
        let open = MapActivity(visible: true, background: false)
        #expect(open.pollsHeardNodes(.all))
        #expect(open.pollsHeardNodes(.heard))
        #expect(!open.pollsHeardNodes(.contacts))
        #expect(open.needsLocation(showOwn: true, track: false, heatmap: false))
        #expect(!open.needsLocation(showOwn: false, track: false, heatmap: false))
        for paused in [MapActivity(visible: true, background: true), MapActivity(visible: false, background: false)] {
            #expect(!paused.displaying)
            #expect(!paused.pollsHeardNodes(.all))
            #expect(!paused.pollsHeardNodes(.heard))
            #expect(!paused.needsLocation(showOwn: true, track: false, heatmap: false))
            #expect(paused.needsLocation(showOwn: false, track: true, heatmap: false))
            #expect(paused.needsLocation(showOwn: false, track: false, heatmap: true))
        }
    }
}

extension LiveTrafficTests {
    @Test("Burst rendering selects only the latest 40 eligible flights before layer allocation")
    func boundedAnimations() {
        let flights = (0..<2000).map { i in
            LiveTraffic.Flight(receivedAt: now.addingTimeInterval(Double(i)), replayStart: now,
                               points: [repeaterA, receiver], kind: .message)
        }
        let expired = LiveTraffic.Flight(receivedAt: now, replayStart: now.addingTimeInterval(-60),
                                         points: [repeaterA, receiver], kind: .advert)
        let selected = TrafficPacketAnimator.launchable(flights + [expired], after: .distantPast, now: now)
        #expect(selected == Array(flights.suffix(40)))
        #expect(TrafficPacketAnimator.launchable(flights, after: now, now: now).isEmpty)
    }

    @Test("Diagnostic bursts flush in chunks and preserve counts across a map clear and detach")
    func boundedDiagnostics() {
        let diagnostics = DiagnosticsService()
        let entry = packet(path: [0xAA]).data
        for _ in 0..<2250 { diagnostics.record(.rxLogData(entry)) }
        #expect(diagnostics.rxPacketCount == 2000)
        #expect(diagnostics.recentTraffic.count == 1000)
        diagnostics.clearRecentTraffic()
        for _ in 0..<275 { diagnostics.record(.rxLogData(packet(path: [0xBB]).data)) }
        diagnostics.detach()
        #expect(diagnostics.rxPacketCount == 2525)
        #expect(diagnostics.rxReceiveTimes.count == 2525)
        #expect(diagnostics.eventLog.count == 500)
        #expect(diagnostics.rxLog.count == 500)
        #expect(diagnostics.recentTraffic.count == 525)
        #expect(diagnostics.mapTraffic.count == 275)
        #expect(diagnostics.mapTraffic.allSatisfy { $0.data.pathNodes == [0xBB] })
    }
}
