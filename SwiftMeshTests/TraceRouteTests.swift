//
//  TraceRouteTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
import MeshCore
@testable import SwiftMesh

@Suite("TraceRoute.segments")
@MainActor
struct TraceRouteTests {
    private let origin = TraceRoute.Point(latitude: 35.0, longitude: -81.0)
    private let hopA = TraceRoute.Point(latitude: 35.1, longitude: -81.1)
    private let hopB = TraceRoute.Point(latitude: 35.2, longitude: -81.2)
    private let target = TraceRoute.Point(latitude: 35.3, longitude: -81.3)

    private func trace(_ nodes: [TraceNode]) -> TraceInfo {
        TraceInfo(tag: 1, authCode: 0, flags: 0, pathLength: UInt8(nodes.count), path: nodes)
    }

    private func locate(_ hash: Data, after _: TraceRoute.Point?) -> TraceRoute.Located? {
        let point: TraceRoute.Point? = switch hash {
        case Data([0xAA]): hopA
        case Data([0xBB]): hopB
        default: nil
        }
        return point.map { TraceRoute.Located(point: $0, isEstimated: false) }
    }

    @Test("each located hop becomes a segment carrying that hop's SNR")
    func fullRoute() {
        let segments = TraceRoute.segments(
            trace: trace([TraceNode(hash: 0xAA, snr: 8), TraceNode(hash: 0xBB, snr: -2), TraceNode(hash: nil, snr: -9)]),
            origin: origin, target: target, locate: locate
        )
        #expect(segments == [
            TraceRoute.Segment(start: origin, end: hopA, snr: 8),
            TraceRoute.Segment(start: hopA, end: hopB, snr: -2),
            TraceRoute.Segment(start: hopB, end: target, snr: -9),
        ])
    }

    @Test("an unlocated hop is skipped and the route bridges over it")
    func unlocatedHopSkipped() {
        let segments = TraceRoute.segments(
            trace: trace([TraceNode(hash: 0xCC, snr: 3), TraceNode(hash: 0xBB, snr: 1)]),
            origin: origin, target: nil, locate: locate
        )
        #expect(segments == [TraceRoute.Segment(start: origin, end: hopB, snr: 1)])
    }

    @Test("without an origin the route starts at the first located hop")
    func noOrigin() {
        let segments = TraceRoute.segments(
            trace: trace([TraceNode(hash: 0xAA, snr: 4), TraceNode(hash: 0xBB, snr: 6)]),
            origin: nil, target: nil, locate: locate
        )
        #expect(segments == [TraceRoute.Segment(start: hopA, end: hopB, snr: 6)])
    }

    @Test("SNR colour bands")
    func colours() {
        #expect(TraceRoute.color(forSNR: 9) == .green)
        #expect(TraceRoute.color(forSNR: 5) == .green)
        #expect(TraceRoute.color(forSNR: 0) == .yellow)
        #expect(TraceRoute.color(forSNR: -5) == .yellow)
        #expect(TraceRoute.color(forSNR: -5.1) == .red)
    }
}
