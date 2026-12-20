//
//  WidgetSnapshot.swift
//  SwiftMesh
//
//  Shared between the app and the `SwiftMeshWidgets` extension (this file is
//  compiled into both target modules — see project.yml). A widget extension
//  is a separate, short-lived process with no access to the app's live BLE
//  connection or `MeshCoreSession`, so it can't show a real-time view of
//  anything; the app snapshots the little that's glanceable (connection
//  state, unread count, last message preview) to an App Group container
//  whenever it backgrounds, and the widget just reads that file. iOS only —
//  see docs/PLAN.md for why no macOS widget was attempted.
//

import Foundation

public struct DeviceWidgetSnapshot: Codable, Identifiable, Sendable, Hashable {
    public var id: String { profileID }
    public let profileID: String
    public let displayName: String
    public let isConnected: Bool
    public let unreadCount: Int
    public let lastMessagePreview: String?
    public let updatedAt: Date
    /// When the app built this snapshot. Lets the widget tell a current
    /// "Connected" from one left behind by a killed or suspended app.
    /// Old files without it decode as `.distantPast`, i.e. stale.
    public let snapshotAt: Date
    /// Known contacts and repeaters for this device, so a Siri mesh-analysis
    /// request (which has no live session to ask) can still report something
    /// beyond connection/unread counts. Defaulted in `init(from:)` so a
    /// snapshot file written by an older build (before these fields existed)
    /// still decodes instead of being silently dropped by `WidgetSnapshotStore.load()`.
    public let contactCount: Int
    public let repeaterCount: Int
    /// Raw millivolts, matching how the rest of the app shows battery
    /// (Diagnostics, Device tab) — the vendored package's own doc comment
    /// warns that converting this to a percentage needs a hardware-specific
    /// battery curve it doesn't provide, so this app never invents one.
    /// `nil` before the device has reported it at least once.
    public let batteryMillivolts: Int?
    /// The node's own advertised position (nil when it has none set).
    public let latitude: Double?
    public let longitude: Double?
    /// The latest message split up for the Live Activity: who sent it, where
    /// ("#channel", a room's name — nil for a direct chat), its kind
    /// (`MessageKind` raw value) and the text without the sender prefix.
    public let lastMessageSender: String?
    public let lastMessageConversation: String?
    public let lastMessageKind: String?
    public let lastMessageBody: String?
    /// The radio's last-packet RSSI/SNR and noise floor, from the most recent
    /// stats request. Only the connected device has these.
    public let rssi: Int?
    public let snr: Double?
    public let noiseFloor: Int?
    /// Contacts whose advert was heard in the last hour.
    public let nodesHeardLastHour: Int?

    public init(
        profileID: String,
        displayName: String,
        isConnected: Bool,
        unreadCount: Int,
        lastMessagePreview: String?,
        updatedAt: Date,
        snapshotAt: Date = .now,
        contactCount: Int = 0,
        repeaterCount: Int = 0,
        batteryMillivolts: Int? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        lastMessageSender: String? = nil,
        lastMessageConversation: String? = nil,
        lastMessageKind: String? = nil,
        lastMessageBody: String? = nil,
        rssi: Int? = nil,
        snr: Double? = nil,
        noiseFloor: Int? = nil,
        nodesHeardLastHour: Int? = nil
    ) {
        self.profileID = profileID
        self.displayName = displayName
        self.isConnected = isConnected
        self.unreadCount = unreadCount
        self.lastMessagePreview = lastMessagePreview
        self.updatedAt = updatedAt
        self.snapshotAt = snapshotAt
        self.contactCount = contactCount
        self.repeaterCount = repeaterCount
        self.batteryMillivolts = batteryMillivolts
        self.latitude = latitude
        self.longitude = longitude
        self.lastMessageSender = lastMessageSender
        self.lastMessageConversation = lastMessageConversation
        self.lastMessageKind = lastMessageKind
        self.lastMessageBody = lastMessageBody
        self.rssi = rssi
        self.snr = snr
        self.noiseFloor = noiseFloor
        self.nodesHeardLastHour = nodesHeardLastHour
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        profileID = try container.decode(String.self, forKey: .profileID)
        displayName = try container.decode(String.self, forKey: .displayName)
        isConnected = try container.decode(Bool.self, forKey: .isConnected)
        unreadCount = try container.decode(Int.self, forKey: .unreadCount)
        lastMessagePreview = try container.decodeIfPresent(String.self, forKey: .lastMessagePreview)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        snapshotAt = try container.decodeIfPresent(Date.self, forKey: .snapshotAt) ?? .distantPast
        contactCount = try container.decodeIfPresent(Int.self, forKey: .contactCount) ?? 0
        repeaterCount = try container.decodeIfPresent(Int.self, forKey: .repeaterCount) ?? 0
        batteryMillivolts = try container.decodeIfPresent(Int.self, forKey: .batteryMillivolts)
        latitude = try container.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try container.decodeIfPresent(Double.self, forKey: .longitude)
        lastMessageSender = try container.decodeIfPresent(String.self, forKey: .lastMessageSender)
        lastMessageConversation = try container.decodeIfPresent(String.self, forKey: .lastMessageConversation)
        lastMessageKind = try container.decodeIfPresent(String.self, forKey: .lastMessageKind)
        lastMessageBody = try container.decodeIfPresent(String.self, forKey: .lastMessageBody)
        rssi = try container.decodeIfPresent(Int.self, forKey: .rssi)
        snr = try container.decodeIfPresent(Double.self, forKey: .snr)
        noiseFloor = try container.decodeIfPresent(Int.self, forKey: .noiseFloor)
        nodesHeardLastHour = try container.decodeIfPresent(Int.self, forKey: .nodesHeardLastHour)
    }
}

/// Rough charge of a single-cell LiPo from its voltage (3.3 V empty, 4.2 V
/// full). Only an estimate — the node reports voltage, not charge — so every
/// place that shows it marks it with "≈" and shows the voltage alongside.
public enum BatteryEstimate {
    public static func percent(millivolts: Int) -> Int {
        let fraction = (Double(millivolts) - 3300) / (4200 - 3300)
        return Int((min(max(fraction, 0), 1) * 100).rounded())
    }
}

extension DeviceWidgetSnapshot {
    /// How old a snapshot can be before surfaces stop trusting its
    /// connection state. The app refreshes on every status change while
    /// running, so anything older means the app was killed or suspended.
    public static let staleAfter: TimeInterval = 15 * 60

    public func isStale(at date: Date = .now) -> Bool {
        date.timeIntervalSince(snapshotAt) > Self.staleAfter
    }

    /// Connection state a surface should show: never "connected" from a
    /// stale snapshot.
    public func isConnectedAndFresh(at date: Date = .now) -> Bool {
        isConnected && !isStale(at: date)
    }

    /// Drops all message text (preview, sender, conversation, body), for
    /// when widgets are off and nothing on the Lock Screen needs it.
    public func withoutPreview() -> DeviceWidgetSnapshot {
        copy(isConnected: isConnected, lastMessagePreview: nil, keepsMessageDetails: false)
    }

    /// Copies every field, changing only the connection state and preview.
    /// Built field by field so a snapshot passing through here keeps its
    /// position, radio stats and the rest (an earlier version rebuilt only
    /// the original fields and silently dropped the newer ones).
    public func copy(isConnected: Bool, lastMessagePreview: String?, keepsMessageDetails: Bool = true) -> DeviceWidgetSnapshot {
        DeviceWidgetSnapshot(
            profileID: profileID, displayName: displayName, isConnected: isConnected,
            unreadCount: unreadCount, lastMessagePreview: lastMessagePreview, updatedAt: updatedAt,
            snapshotAt: snapshotAt, contactCount: contactCount, repeaterCount: repeaterCount,
            batteryMillivolts: batteryMillivolts,
            latitude: latitude, longitude: longitude,
            lastMessageSender: keepsMessageDetails ? lastMessageSender : nil,
            lastMessageConversation: keepsMessageDetails ? lastMessageConversation : nil,
            lastMessageKind: lastMessageKind,
            lastMessageBody: keepsMessageDetails ? lastMessageBody : nil,
            rssi: rssi, snr: snr, noiseFloor: noiseFloor,
            nodesHeardLastHour: nodesHeardLastHour
        )
    }
}

public enum WidgetSnapshotStore {
    /// Must match the App Group entitlement on both the SwiftMesh and
    /// SwiftMeshWidgets targets (project.yml).
    public static let appGroupID = "group.dev.swiftmesh.mesh"
    private static let fileName = "widget-snapshot.json"

    public static let widgetsEnabledKey = "statusSurfaceWidgetsEnabled"
    public static let liveActivitiesEnabledKey = "statusSurfaceLiveActivitiesEnabled"
    public static let dynamicIslandEnabledKey = "statusSurfaceDynamicIslandEnabled"

    private static var containerURL: URL? { sharedContainerURL }

    /// Where the app leaves what Siri, Shortcuts and the widgets read when
    /// it isn't running: the App Group container where there is one
    /// (iPhone, iPad, the widget extension), else the app's own Application
    /// Support folder. The Mac app has no App Group, and without this
    /// fallback a shortcut run there before the app had published its lists
    /// couldn't resolve a radio or conversation at all.
    public static var sharedContainerURL: URL? {
        // Not "if the group container exists": macOS hands back a Group
        // Containers path even to an app without the entitlement, and
        // writes there fail silently under the sandbox.
        #if !os(macOS)
        if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            return group
        }
        #endif
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = support.appendingPathComponent("SwiftMesh", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var appGroupDefaults: UserDefaults? {
        UserDefaults(suiteName: appGroupID)
    }

    public static var isWidgetEnabled: Bool {
        boolValue(forKey: widgetsEnabledKey, defaultValue: true)
    }

    public static var isLiveActivityEnabled: Bool {
        boolValue(forKey: liveActivitiesEnabledKey, defaultValue: false)
    }

    public static var isDynamicIslandEnabled: Bool {
        boolValue(forKey: dynamicIslandEnabledKey, defaultValue: false)
    }

    private static func boolValue(forKey key: String, defaultValue: Bool) -> Bool {
        if let value = appGroupDefaults?.value(forKey: key) as? Bool {
            return value
        }
        if let value = UserDefaults.standard.value(forKey: key) as? Bool {
            return value
        }
        return defaultValue
    }

    public static func setFeatureEnabled(_ value: Bool, forKey key: String) {
        UserDefaults.standard.set(value, forKey: key)
        appGroupDefaults?.set(value, forKey: key)
    }

    public static func setLiveActivitySurfaceEnabled(_ enabled: Bool) {
        setFeatureEnabled(enabled, forKey: liveActivitiesEnabledKey)
        if !enabled {
            setFeatureEnabled(false, forKey: dynamicIslandEnabledKey)
        }
    }

    public static func syncLiveActivitySurfaceSettingsToSharedDefaults() {
        setFeatureEnabled(isLiveActivityEnabled, forKey: liveActivitiesEnabledKey)
        setFeatureEnabled(isDynamicIslandEnabled, forKey: dynamicIslandEnabledKey)
        setFeatureEnabled(isWidgetEnabled, forKey: widgetsEnabledKey)
    }

    public static func loadSurfacesEnabledSnapshots() -> [DeviceWidgetSnapshot] {
        guard isWidgetEnabled else { return [] }
        return load()
    }

    public static func clear() {
        guard let dir = containerURL else { return }
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(fileName))
    }

    public static func save(_ snapshots: [DeviceWidgetSnapshot]) {
        guard let dir = containerURL else { return }
        guard let data = try? JSONEncoder().encode(snapshots) else { return }
        try? data.write(to: dir.appendingPathComponent(fileName), options: .atomic)
    }

    public static func load() -> [DeviceWidgetSnapshot] {
        guard let dir = containerURL else { return [] }
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)) else { return [] }
        return (try? JSONDecoder().decode([DeviceWidgetSnapshot].self, from: data)) ?? []
    }
}
