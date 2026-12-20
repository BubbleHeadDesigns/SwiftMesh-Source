//
//  StatusActivityModels.swift
//  SwiftMesh
//
//  Shared models for Live Activity payloads and preview summaries.
//

#if os(iOS) && canImport(ActivityKit)
import ActivityKit
import Foundation

public struct MeshStatusActivityAttributes: ActivityAttributes, Sendable {
    /// One row of the "other saved devices" list (Lock Screen only — the
    /// Dynamic Island has no room for it). Only one device ever connects
    /// at a time by design, so this is NOT a connection-status breakdown —
    /// it's a short list of OTHER saved devices (not the one currently
    /// active) that have unread mail waiting, so a glance can surface
    /// "you also have 3 unread on Repeater B" instead of a meaningless
    /// per-device connected/disconnected tally.
    public struct DeviceStatusLine: Codable, Hashable, Sendable, Identifiable {
        public var id: String { profileID }
        public var profileID: String
        public var name: String
        public var unreadCount: Int

        public init(profileID: String, name: String, unreadCount: Int) {
            self.profileID = profileID
            self.name = name
            self.unreadCount = unreadCount
        }
    }

    public struct ContentState: Codable, Hashable, Sendable {
        public var summary: String
        public var detailLine: String
        /// Whether the one device that can be connected at a time (see
        /// this type's header note) currently is. Never a count of how
        /// many of several saved devices happen to be connected — exactly
        /// one ever can be, so that count would always just be 0 or 1.
        public var isConnected: Bool
        public var unreadCount: Int
        public var totalDevices: Int
        public var updatedAt: Date
        /// Latest message text (sender-prefixed when known) — the one thing
        /// a lock-screen glance is actually for. Optional so the widget
        /// falls back gracefully against an older app build's payload.
        public var latestPreview: String?
        /// The active device's battery in millivolts. The widget shows it
        /// as volts next to an approximate percentage (`BatteryEstimate`).
        /// `nil` until the device has reported a level.
        public var batteryMillivolts: Int?
        /// The active device's known contact/repeater counts — packed in
        /// so the lock screen says more than just "connected" and "N
        /// unread", without needing a live session (this is a snapshot).
        public var contactCount: Int
        public var repeaterCount: Int
        /// Other saved devices (not the active one) with unread mail
        /// waiting — see `DeviceStatusLine`'s header note for why this
        /// replaced the old per-device connected/disconnected breakdown.
        /// Capped to keep the payload small — ActivityKit content updates
        /// have a real size limit, and a lock screen has no room for a
        /// long list anyway.
        public var deviceLines: [DeviceStatusLine]
        /// The active device's name alone (`summary` adds its state).
        public var nodeName: String?
        /// The active node's position; see `DeviceWidgetSnapshot`.
        public var latitude: Double?
        public var longitude: Double?
        /// The latest message split into sender / where / text, with its
        /// time. See `DeviceWidgetSnapshot.lastMessageSender`.
        public var lastSender: String?
        public var lastConversation: String?
        public var lastKind: String?
        public var lastBody: String?
        public var lastMessageAt: Date?
        /// Radio stats and recent activity for the stats row.
        public var rssi: Int?
        public var snr: Double?
        public var noiseFloor: Int?
        public var nodesHeardLastHour: Int?

        public init(
            summary: String,
            detailLine: String,
            isConnected: Bool,
            unreadCount: Int,
            totalDevices: Int,
            updatedAt: Date,
            latestPreview: String? = nil,
            batteryMillivolts: Int? = nil,
            contactCount: Int = 0,
            repeaterCount: Int = 0,
            deviceLines: [DeviceStatusLine] = [],
            nodeName: String? = nil,
            latitude: Double? = nil,
            longitude: Double? = nil,
            lastSender: String? = nil,
            lastConversation: String? = nil,
            lastKind: String? = nil,
            lastBody: String? = nil,
            lastMessageAt: Date? = nil,
            rssi: Int? = nil,
            snr: Double? = nil,
            noiseFloor: Int? = nil,
            nodesHeardLastHour: Int? = nil
        ) {
            self.summary = summary
            self.detailLine = detailLine
            self.isConnected = isConnected
            self.unreadCount = unreadCount
            self.totalDevices = totalDevices
            self.updatedAt = updatedAt
            self.latestPreview = latestPreview
            self.batteryMillivolts = batteryMillivolts
            self.contactCount = contactCount
            self.repeaterCount = repeaterCount
            self.deviceLines = deviceLines
            self.nodeName = nodeName
            self.latitude = latitude
            self.longitude = longitude
            self.lastSender = lastSender
            self.lastConversation = lastConversation
            self.lastKind = lastKind
            self.lastBody = lastBody
            self.lastMessageAt = lastMessageAt
            self.rssi = rssi
            self.snr = snr
            self.noiseFloor = noiseFloor
            self.nodesHeardLastHour = nodesHeardLastHour
        }
    }

    public let title: String

    public init(title: String) {
        self.title = title
    }
}
#endif
