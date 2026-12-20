//
//  WorkspaceTabOrderTests.swift
//  SwiftMeshTests
//

import Testing
@testable import SwiftMesh

@Suite("WorkspaceTab order")
struct WorkspaceTabOrderTests {
    @Test("nothing saved gives the default order")
    func emptyIsDefault() {
        #expect(WorkspaceTab.order(from: "") == WorkspaceTab.defaultOrder)
    }

    @Test("a saved order round-trips")
    func roundTrip() {
        let order: [WorkspaceTab] = [.map, .chats, .incident, .device, .contacts, .diagnostics]
        #expect(WorkspaceTab.order(from: WorkspaceTab.stored(order)) == order)
    }

    @Test("unknown and repeated names are dropped and missing tabs added at the end")
    func repairsBadInput() {
        let order = WorkspaceTab.order(from: "map,bogus,map,chats")
        #expect(order.prefix(2) == [.map, .chats])
        #expect(Set(order) == Set(WorkspaceTab.allCases))
        #expect(order.count == WorkspaceTab.allCases.count)
    }
}
