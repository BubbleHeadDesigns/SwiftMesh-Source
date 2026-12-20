//
//  NodeCompassTests.swift
//  SwiftMeshTests
//

import Testing
@testable import SwiftMesh

@Suite("NodeCompass.arrowRotation")
struct NodeCompassTests {
    @Test("facing the target points straight up")
    func facingTarget() {
        #expect(NodeCompass.arrowRotation(bearingToTarget: 90, heading: 90) == 0)
    }

    @Test("target behind points down")
    func targetBehind() {
        #expect(NodeCompass.arrowRotation(bearingToTarget: 0, heading: 180) == 180)
    }

    @Test("result wraps into 0..<360")
    func wraps() {
        #expect(NodeCompass.arrowRotation(bearingToTarget: 10, heading: 350) == 20)
        #expect(NodeCompass.arrowRotation(bearingToTarget: 350, heading: 10) == 340)
    }

    @Test("no compass means relative to north")
    func noHeading() {
        #expect(NodeCompass.arrowRotation(bearingToTarget: 135, heading: nil) == 135)
    }
}
