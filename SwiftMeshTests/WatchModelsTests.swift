// Modified 2026-12-20 by BubbleHead Designs for source distribution (synthetic test fixtures).
//
//  WatchModelsTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh

struct WatchModelsTests {
    private let canned = ["On my way", "Copy that", "Standing by"]

    @Test func questionsOfferYesAndNoFirst() {
        let replies = WatchQuickReplies.suggestions(lastIncoming: "Coming to the meetup?", canned: canned)
        #expect(Array(replies.prefix(3)) == ["Yes", "No", "Not sure"])
        #expect(replies.contains("Copy that"))
    }

    @Test func whereAreYouOffersArrivalPhrasesWithoutDuplicatingCanned() {
        let replies = WatchQuickReplies.suggestions(lastIncoming: "where are you", canned: canned)
        #expect(replies.first == "On my way")
        #expect(replies.filter { $0 == "On my way" }.count == 1)
    }

    @Test func noIncomingMessageFallsBackToCanned() {
        #expect(WatchQuickReplies.suggestions(lastIncoming: nil, canned: canned) == canned)
    }

    @Test func suggestionsAreCapped() {
        let many = (1...10).map { "Reply \($0)" }
        #expect(WatchQuickReplies.suggestions(lastIncoming: "ok?", canned: many).count == WatchQuickReplies.maxCount)
    }

    @Test func quietBadgeForMutedOrMentionsOnlyUnlessMentioned() {
        func chat(_ level: String?, mention: Bool) -> WatchChatSummary {
            WatchChatSummary(threadKey: "p|channel:0", title: "Public", lastMessagePreview: nil, unreadCount: 3,
                             updatedAt: .now, notificationLevel: level, hasUnreadMention: mention, isChannel: true)
        }
        #expect(chat("mute", mention: false).hasQuietBadge)
        #expect(chat("mentions", mention: false).hasQuietBadge)
        #expect(!chat("mentions", mention: true).hasQuietBadge)
        #expect(!chat("all", mention: false).hasQuietBadge)
        #expect(!chat(nil, mention: false).hasQuietBadge)
    }

    @Test func batteryPercentMatchesThePhoneEstimate() {
        for millivolts in [3200, 3300, 3750, 4100, 4300] {
            let status = WatchStatusSummary(isConnected: true, deviceDisplayName: nil, totalUnreadCount: 0, updatedAt: .now, batteryMillivolts: millivolts)
            #expect(status.batteryPercent == BatteryEstimate.percent(millivolts: millivolts))
        }
    }

    @Test func complicationsReloadOnlyForWhatTheyDraw() {
        let base = WatchStatusSummary(isConnected: true, deviceDisplayName: "Base", totalUnreadCount: 1, updatedAt: .now,
                                      batteryMillivolts: 4000, rssi: -90, lastSender: "Ann")
        let signalOnly = WatchStatusSummary(isConnected: true, deviceDisplayName: "Base", totalUnreadCount: 1, updatedAt: .now,
                                            batteryMillivolts: 4002, rssi: -70, lastSender: "Ann")
        let newSender = WatchStatusSummary(isConnected: true, deviceDisplayName: "Base", totalUnreadCount: 1, updatedAt: .now,
                                           batteryMillivolts: 4000, rssi: -90, lastSender: "Bob")
        #expect(!signalOnly.complicationDiffers(from: base))
        #expect(newSender.complicationDiffers(from: base))
        #expect(base.complicationDiffers(from: nil))
    }

    @Test func relativeBearingWrapsAroundNorth() {
        #expect(WatchCompass.relativeBearing(target: 10, heading: 350) == 20)
        #expect(WatchCompass.relativeBearing(target: 350, heading: 10) == -20)
        #expect(WatchCompass.relativeBearing(target: 180, heading: 0) == 180)
        #expect(WatchCompass.relativeBearing(target: 90, heading: 90) == 0)
    }

    @Test func onTargetWithinTenDegreesEitherSide() {
        #expect(WatchCompass.isOnTarget(target: 5, heading: 355))
        #expect(WatchCompass.isOnTarget(target: 100, heading: 90))
        #expect(!WatchCompass.isOnTarget(target: 111, heading: 100))
    }

    @Test func locationMessageUsesFiveDecimals() {
        #expect(WatchCompass.locationMessage(latitude: 12.345674, longitude: -123.456703) == "My location: 12.34567, -123.45670")
    }

    @Test func olderPayloadsWithoutNewFieldsStillDecode() throws {
        let json = #"{"threadKey":"p|direct:AB","title":"Ann","unreadCount":1,"updatedAt":0}"#
        let chat = try JSONDecoder().decode(WatchChatSummary.self, from: Data(json.utf8))
        #expect(chat.notificationLevel == nil)
        #expect(!chat.hasQuietBadge)
        let message = try JSONDecoder().decode(WatchMessage.self, from: Data(#"{"id":"1","text":"hi","isOutgoing":true,"timestamp":0}"#.utf8))
        #expect(message.delivery == nil)
    }
}
