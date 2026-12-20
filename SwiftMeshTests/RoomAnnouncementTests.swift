// Modified 2026-12-20 by BubbleHead Designs for source distribution (synthetic test fixtures).
//
//  RoomAnnouncementTests.swift
//  SwiftMeshTests
//

import Testing
@testable import SwiftMesh

@Suite("RoomAnnouncement.isAnnouncement")
struct RoomAnnouncementTests {
    private let roomKey = "ab12cd34efefefefefefefefefefefefefefefefefefefefefefefefefefefef"

    @Test("a post authored by the room's own key prefix is an announcement")
    func ownPrefix() {
        #expect(RoomAnnouncement.isAnnouncement(authorPrefixHex: "ab12cd34", roomKeyHex: roomKey))
        #expect(RoomAnnouncement.isAnnouncement(authorPrefixHex: "AB12CD34", roomKeyHex: roomKey))
    }

    @Test("a member's post is not an announcement")
    func memberPost() {
        #expect(!RoomAnnouncement.isAnnouncement(authorPrefixHex: "deadbeef", roomKeyHex: roomKey))
    }

    @Test("missing author or room key is not an announcement")
    func missingData() {
        #expect(!RoomAnnouncement.isAnnouncement(authorPrefixHex: nil, roomKeyHex: roomKey))
        #expect(!RoomAnnouncement.isAnnouncement(authorPrefixHex: "", roomKeyHex: roomKey))
        #expect(!RoomAnnouncement.isAnnouncement(authorPrefixHex: "ab12cd34", roomKeyHex: nil))
    }
}
