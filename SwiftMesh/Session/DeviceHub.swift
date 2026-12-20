//
//  DeviceHub.swift
//  SwiftMesh
//
//  App-wide owner of every `DeviceConnection`, their `DeviceServices`, and
//  the `DeviceProfile` rows that let a device be reconnected automatically
//  after a relaunch (Must: "Multiple node profiles"). Injected into the
//  SwiftUI environment from `SwiftMeshApp`.
//
//  Only one device may be actively connected at a time — multiple saved
//  profiles stay listed (and, per-profile, "reconnect on launch"-eligible)
//  for switching between, but connecting to one disconnects whichever
//  other one currently holds the radio. `connect(_:)` below is the one
//  path every connect flow — a fresh scan pairing, a saved profile at
//  launch, or picking a different saved device — funnels through, so this
//  is enforced in exactly one place. (Confirmed against real behavior:
//  multiple simultaneous connections weren't a feature worth having, they
//  were the actual bug — this app talks to one radio at a time.)
//

import Foundation
import MeshCore
import Observation
import SwiftData
import UserNotifications
#if os(iOS)
import WidgetKit
#endif

@MainActor
@Observable
public final class DeviceHub {
    private static weak var activeHub: DeviceHub?
    /// A direct, non-environment accessor — added alongside the fix for
    /// `@Environment(DeviceHub.self)` fatal-erroring when AppSettingsView is
    /// evaluated as a sheet presented from `ConnectionStatusBar`'s menu
    /// (confirmed live via a hung-process sample: main thread parked in
    /// Swift's fatal-error path under `EnvironmentValues.subscript.getter`,
    /// the same "detached hosting context" failure this app already hit
    /// once for `ActionToastCenter` and again today for
    /// `MQTTBridgeService`/`LocalAPIServer`). Used only where that's been
    /// confirmed to matter (AppSettingsView) — every other `@Environment(
    /// DeviceHub.self)` read in the app is presented differently and has
    /// not shown this failure.
    public static var shared: DeviceHub? { activeHub }
    public let bleCentral = BLECentral.shared
    public private(set) var connections: [DeviceConnection] = []
    /// The connection `launch()` picked as "most recently used" and asked
    /// to auto-reconnect (nil if no saved profile has "Reconnect on
    /// Launch" enabled). `RootView` prefers this over `connections.first`
    /// when choosing its initial sidebar selection — `connections`' order
    /// is just SwiftData's unsorted fetch order, unrelated to which device
    /// is actually connecting, so defaulting to array position zero showed
    /// whichever saved device happened to be fetched first (confirmed
    /// live: a disabled, powered-off node) instead of the one this class
    /// itself decided to reconnect.
    public private(set) var preferredConnectionID: DeviceConnection.ID?
    let appLock = AppLockController()
    private var didLaunch = false

    private let modelContext: ModelContext
    private var servicesByConnectionID: [DeviceConnection.ID: DeviceServices] = [:]

    public init(modelContext: ModelContext) {
        self.modelContext = modelContext
        Self.activeHub = self
    }

    /// Used by a foreground App Intent. Bluetooth sessions are process-local,
    /// so this intentionally succeeds only when SwiftMesh currently owns a
    /// connected companion rather than claiming a background transmission.
    static func sendForegroundAdvertisement(flood: Bool) async -> Bool {
        guard let activeHub else { return false }
        return await activeHub.sendManualAdvertisement(flood: flood)
    }

    /// Sends only through an already-connected foreground companion. App
    /// Intents must not claim that iOS can recreate a BLE session in the
    /// background after the app has been suspended or terminated.
    ///
    /// `onlyIfActiveProfileIs`, when non-nil, requires the currently
    /// connected device's profile to match before sending — for the Watch,
    /// whose cached thread list can still show a device the phone has since
    /// switched away from. A stale Watch thread would otherwise silently
    /// send through whichever device happens to be connected now, which
    /// could hit an unrelated channel/contact at the same index/key on that
    /// device. Siri and the Local API don't pass this — both are already
    /// documented as targeting "whichever device is connected," a
    /// deliberate, narrower scope than the Watch's per-device thread list.
    static func sendForegroundDirectMessage(
        text: String,
        toPublicKeyHex publicKeyHex: String,
        onlyIfActiveProfileIs expectedProfileID: String? = nil
    ) async -> Bool {
        guard let activeHub else { return false }
        if let expectedProfileID,
           activeHub.connections.first(where: { $0.state == .connected })?.profileID != expectedProfileID {
            return false
        }
        return await activeHub.sendDirectMessage(text: text, toPublicKeyHex: publicKeyHex)
    }

    /// Same rationale as sendForegroundDirectMessage above, for a channel.
    static func sendForegroundChannelMessage(
        text: String,
        channelIndex: UInt8,
        onlyIfActiveProfileIs expectedProfileID: String? = nil
    ) async -> Bool {
        guard let activeHub else { return false }
        if let expectedProfileID,
           activeHub.connections.first(where: { $0.state == .connected })?.profileID != expectedProfileID {
            return false
        }
        return await activeHub.sendChannelMessage(text: text, channelIndex: channelIndex)
    }

    // MARK: - Shortcuts (MeshShortcutsIntents.swift)

    /// Waits up to `timeout` for the app to have set up (the hub is created
    /// with the main window, after a cold launch from Shortcuts).
    static func waitForHub(timeout: Duration) async throws -> Bool {
        try Task.checkCancellation()
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while activeHub == nil, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        return activeHub != nil
    }

    /// Starts connecting the radio a shortcut needs — `profileID`, or the
    /// last-used one — if nothing is connected or connecting. The app
    /// reconnects on launch, but not when it's merely sitting in the
    /// background after Bluetooth dropped.
    static func reconnectForShortcut(profileID: String?) {
        guard let hub = activeHub else { return }
        if hub.connections.contains(where: { $0.state == .connected && (profileID == nil || $0.profileID == profileID) }) { return }
        let target = hub.connections.first(where: { $0.profileID == profileID })
            ?? hub.connections.first(where: { $0.id == hub.preferredConnectionID })
            ?? hub.connections.first
        guard let target, target.state != .connecting else { return }
        hub.connect(target)
    }

    /// Waits up to `timeout` for the app to own a connected radio, matching
    /// `profileID` when given. Returns false if it never does (app not
    /// running, radio off or out of range).
    static func waitForConnection(profileID: String? = nil, timeout: Duration) async throws -> Bool {
        try Task.checkCancellation()
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if let hub = activeHub,
               hub.connections.contains(where: { $0.state == .connected && (profileID == nil || $0.profileID == profileID) }) {
                return true
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    /// Starts connecting a saved device. False if the app isn't running or
    /// the device isn't saved here.
    static func connectSavedDevice(profileID: String) -> Bool {
        guard let hub = activeHub,
              let connection = hub.connections.first(where: { $0.profileID == profileID }) else { return false }
        if connection.state != .connected { hub.connect(connection) }
        return true
    }

    static func disconnectSavedDevice(profileID: String) async -> Bool {
        guard let hub = activeHub,
              let connection = hub.connections.first(where: { $0.profileID == profileID }) else { return false }
        await connection.disconnect()
        return true
    }

    /// Newest first. Reads the app's own context, so it sees every message
    /// the running app has stored; nil when the app hasn't set up yet.
    static func recentMessages(profileID: String, threadID: String, limit: Int, unreadOnly: Bool) -> [PersistedMessage]? {
        guard let hub = activeHub else { return nil }
        var descriptor = FetchDescriptor<PersistedMessage>(
            predicate: #Predicate { $0.deviceProfileID == profileID && !$0.isDeletedLocally && !$0.isKeywordFiltered },
            sortBy: [SortDescriptor(\.receivedAt, order: .reverse), SortDescriptor(\.id)]
        )
        // threadID is computed, so it can't go in the predicate; fetch a
        // bounded window and filter.
        descriptor.fetchLimit = max(limit * 20, 200)
        let fetched = (try? hub.modelContext.fetch(descriptor)) ?? []
        return Array(
            fetched.lazy
                .filter { $0.threadID == threadID && (!unreadOnly || (!$0.isRead && !$0.isOutgoing)) }
                .prefix(limit)
        )
    }

    private func sendManualAdvertisement(flood: Bool) async -> Bool {
        guard let connection = connections.first(where: { $0.state == .connected }),
              let services = services(for: connection) else { return false }
        return await services.nodeConfig.sendManualAdvertisement(flood: flood)
    }

    private func sendDirectMessage(text: String, toPublicKeyHex publicKeyHex: String) async -> Bool {
        guard let connection = connections.first(where: { $0.state == .connected }),
              let services = services(for: connection) else { return false }
        let profileID = connection.profileID
        let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate {
            $0.deviceProfileID == profileID && $0.publicKeyHex == publicKeyHex
        })
        guard let contact = try? modelContext.fetch(descriptor).first else { return false }
        // sendDirect returns nil when it rejects the send outright (no live
        // session, or the text exceeds MeshMessageLimits) — this used to
        // report success regardless, so the "Send Mesh Message" Siri intent
        // could say a message was queued when it never actually was.
        return services.messaging.sendDirect(text: text, toContact: contact) != nil
    }

    private func sendChannelMessage(text: String, channelIndex: UInt8) async -> Bool {
        guard let connection = connections.first(where: { $0.state == .connected }),
              let services = services(for: connection) else { return false }
        let profileID = connection.profileID
        let descriptor = FetchDescriptor<PersistedChannel>(predicate: #Predicate {
            $0.deviceProfileID == profileID && $0.index == channelIndex
        })
        guard (try? modelContext.fetch(descriptor).first) != nil else { return false }
        return services.messaging.sendChannel(text: text, channelIndex: channelIndex) != nil
    }

    /// Called once at app launch: restores every remembered profile into the
    /// device list, and reconnects only the single most-recently-used
    /// profile marked `autoConnectOnLaunch` — not every such profile. With
    /// more than one device marked "reconnect on launch" (each device's own
    /// toggle, in its Device tab), this used to reconnect *all* of them at
    /// once, which is exactly the one-radio-at-a-time bug: every saved
    /// device stays listed here regardless, but only one actually connects.
    public func launch() async {
        // Runs from each window's RootView `.task`, but the hub is shared
        // app-wide. A second run (a second macOS window, or reopening the
        // last window from the Dock) restored every profile again,
        // appending duplicate connections and disconnecting the live one.
        guard !didLaunch else { return }
        didLaunch = true
        NotificationManager.shared.requestAuthorization()
        NotificationManager.shared.onQuickReply = { [weak self] info, text in
            self?.handleQuickReply(info, text: text)
        }
        NotificationManager.shared.onOpenThread = { info in
            NotificationCenter.default.post(name: .swiftMeshOpenThread, object: info)
        }
        NotificationManager.shared.onMarkAsRead = { [weak self] info in
            self?.handleMarkAsRead(info)
        }
        let descriptor = FetchDescriptor<DeviceProfile>()
        guard let profiles = try? modelContext.fetch(descriptor) else { return }
        let target = Self.launchTarget(in: profiles)
        // CoreBluetooth can return links before the store is open, including
        // links for profiles no longer present after a backup replacement.
        let selectedBLE = target.flatMap { profile in
            profile.transportRawValue == "ble" ? UUID(uuidString: profile.transportAddress) : nil
        }
        bleCentral.finishRestoration(keeping: selectedBLE)
        for profile in profiles {
            guard let connection = restore(profile), profile.id == target?.id else { continue }
            preferredConnectionID = connection.id
            connect(connection)
        }
    }

    /// A restored store can have equal timestamps. Break ties by stable ID
    /// so the fetch order cannot decide which radio gets the session.
    static func launchTarget(in profiles: [DeviceProfile]) -> DeviceProfile? {
        profiles.filter(\.autoConnectOnLaunch).max {
            if $0.lastConnectedAt == $1.lastConnectedAt { return $0.id > $1.id }
            return $0.lastConnectedAt < $1.lastConnectedAt
        }
    }

    func services(for connection: DeviceConnection) -> DeviceServices? {
        servicesByConnectionID[connection.id]
    }

    /// `force` writes the widget and Siri files now; otherwise they're
    /// refreshed at most once a minute (see `refreshWidgetSnapshots`).
    private func refreshStatusSurfaces(modelContext: ModelContext, force: Bool = false) {
        // Siri and the log analyzer read this in-process copy first, so
        // they work on macOS (no App Group file) and with widgets off.
        let snapshots = makeStatusSnapshots(modelContext: modelContext)
        LiveStatusSnapshots.update(snapshots)
        updateBadgeCount(total: snapshots.reduce(0) { $0 + $1.unreadCount })
        #if os(iOS)
        // The Live Activity rate-limits itself (StatusSurfaceManager).
        Task { await StatusSurfaceManager.shared.syncWith(snapshots: snapshots) }
        refreshLiveActivityRadioStatsIfStale(modelContext: modelContext)
        if force || Date.now.timeIntervalSince(lastWidgetFileRefreshAt) >= Self.widgetFileRefreshInterval {
            writeWidgetFiles(snapshots: snapshots, modelContext: modelContext)
        } else if trailingWidgetFileRefreshTask == nil {
            // One refresh at the end of the minute, so the last message of
            // a busy spell still reaches the widgets.
            let wait = Self.widgetFileRefreshInterval - Date.now.timeIntervalSince(lastWidgetFileRefreshAt)
            trailingWidgetFileRefreshTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(1, wait)))
                guard let self, !Task.isCancelled else { return }
                self.trailingWidgetFileRefreshTask = nil
                self.writeWidgetFiles(snapshots: self.makeStatusSnapshots(modelContext: modelContext), modelContext: modelContext)
            }
        }
        #endif
    }

    private let statusRefresh = UnreadRefresh()

    /// A continuous drain should still advance the badge. The widget
    /// file and directory keep their separate one-minute write budget.
    func readThroughEnd(profileID: String) {
        guard connections.contains(where: { $0.profileID == profileID }) else { return }
        statusRefresh.cancel()
        refreshStatusSurfaces(modelContext: modelContext)
    }

    func storeDidChange(modelContext: ModelContext) {
        scheduleStatusSurfaceRefresh(modelContext: modelContext)
    }

    private func scheduleStatusSurfaceRefresh(modelContext: ModelContext) {
        statusRefresh.schedule(after: .milliseconds(500)) { [weak self] in
            self?.refreshStatusSurfaces(modelContext: modelContext)
        }
    }

    /// Requesting `.badge` authorization (`NotificationManager
    /// .requestAuthorization`) only lets the app SHOW a badge — it doesn't
    /// make the system compute one. Nothing else in the app ever called
    /// `setBadgeCount`/set `UNMutableNotificationContent.badge`, so the icon
    /// never carried a number even with the permission granted. Summed
    /// across every connected profile (not just the active one) to match
    /// the badge convention of Mail/Messages: one app-wide total, not
    /// "whichever device happens to be selected right now."
    /// `total` is the snapshots' unread sum: only messages that would have
    /// alerted (UnreadCounter), so a muted channel's traffic doesn't raise
    /// the badge and a Mentions Only channel raises it only for mentions.
    private func updateBadgeCount(total: Int) {
        NotificationManager.shared.setBadgeCount(total)
    }

    #if os(iOS)
    /// Refreshes the Siri/Shortcuts contact and channel directory (see
    /// MeshDirectorySnapshot.swift). iOS-only for the same reason as
    /// refreshWidgetSnapshots below: it writes to the App Group container,
    /// and the macOS entitlements file deliberately omits the
    /// application-groups capability (project.yml — adding it there would
    /// require a provisioning profile this project has no dev team for).
    /// So on macOS, contact/channel name resolution for Siri/Shortcuts
    /// isn't available yet — same gap CheckMeshStatusIntent already has.
    private func meshDirectoryEntries(modelContext: ModelContext) -> (contacts: [MeshContactDirectoryEntry], channels: [MeshChannelDirectoryEntry]) {
        var contactEntries: [MeshContactDirectoryEntry] = []
        var channelEntries: [MeshChannelDirectoryEntry] = []
        for connection in connections {
            let profileID = connection.profileID
            let contacts = (try? modelContext.fetch(FetchDescriptor<PersistedContact>(
                predicate: #Predicate { $0.deviceProfileID == profileID }
            ))) ?? []
            contactEntries += contacts.map {
                MeshContactDirectoryEntry(
                    profileID: profileID,
                    deviceDisplayName: connection.displayName,
                    publicKeyHex: $0.publicKeyHex,
                    name: $0.advertisedName,
                    typeRawValue: $0.typeRawValue
                )
            }
            let channels = (try? modelContext.fetch(FetchDescriptor<PersistedChannel>(
                predicate: #Predicate { $0.deviceProfileID == profileID }
            ))) ?? []
            channelEntries += channels.map {
                MeshChannelDirectoryEntry(profileID: profileID, deviceDisplayName: connection.displayName, index: $0.index, name: $0.name)
            }
        }
        return (contactEntries, channelEntries)
    }
    #endif

    func clearLocalLogs() {
        PersistentLogStore.clearAllKnownLogFiles()
        for services in servicesByConnectionID.values {
            services.diagnostics.clearEventLog()
            services.repeaterAdmin.clearLiveLog()
        }
    }

    #if os(iOS)
    /// The widget and Siri files are rewritten at most this often from
    /// message traffic. Each rewrite fetches every contact and channel,
    /// writes two JSON files and reloads every widget; on a busy channel
    /// that ran once per message (after the half-second debounce), all day.
    /// Widgets needn't be fresher than a minute; connection changes and
    /// backgrounding still write immediately.
    private static let widgetFileRefreshInterval: TimeInterval = 60
    private var lastWidgetFileRefreshAt: Date = .distantPast
    private var trailingWidgetFileRefreshTask: Task<Void, Never>?
    private var widgetFileWriteTask: Task<Void, Never>?

    /// Snapshots each connection's glanceable state for the widget
    /// extension, which has no access to the live session, and refreshes
    /// the Siri directory. Called when backgrounding and on return, and
    /// from `refreshStatusSurfaces` at most once a minute.
    func refreshWidgetSnapshots(modelContext: ModelContext) {
        let snapshots = makeStatusSnapshots(modelContext: modelContext)
        LiveStatusSnapshots.update(snapshots)
        updateBadgeCount(total: snapshots.reduce(0) { $0 + $1.unreadCount })
        Task { await StatusSurfaceManager.shared.syncWith(snapshots: snapshots) }
        refreshLiveActivityRadioStatsIfStale(modelContext: modelContext)
        writeWidgetFiles(snapshots: snapshots, modelContext: modelContext)
    }

    private func writeWidgetFiles(snapshots: [DeviceWidgetSnapshot], modelContext: ModelContext) {
        trailingWidgetFileRefreshTask?.cancel()
        trailingWidgetFileRefreshTask = nil
        lastWidgetFileRefreshAt = .now
        let directory = meshDirectoryEntries(modelContext: modelContext)
        // Always written: Siri status and log analysis read this file when
        // the app isn't running. The widget provider applies the widget
        // toggle itself (loadSurfacesEnabledSnapshots). With widgets off,
        // message previews are left out since nothing needs them.
        let stored = WidgetSnapshotStore.isWidgetEnabled ? snapshots : snapshots.map { $0.withoutPreview() }
        // Encoding and writing three JSON files happened on the main actor;
        // the entries are plain values, so do it off it, then reload.
        // Chain submissions on the main actor so older batches cannot
        // overwrite newer snapshots or restore a removed message preview.
        let previousWrite = widgetFileWriteTask
        widgetFileWriteTask = Task.detached(priority: .utility) {
            await previousWrite?.value
            MeshDirectoryStore.saveContacts(directory.contacts)
            MeshDirectoryStore.saveChannels(directory.channels)
            WidgetSnapshotStore.save(stored)
            await MainActor.run { WidgetCenter.shared.reloadAllTimelines() }
        }
    }

    private var liveActivityStatsTask: Task<Void, Never>?

    /// The Live Activity's RSSI/SNR/noise row comes from the radio's stats,
    /// which otherwise are only fetched while Diagnostics is open. Ask the
    /// connected node for them at most once a minute, then update the Live
    /// Activity (only — the widget doesn't show them).
    private func refreshLiveActivityRadioStatsIfStale(modelContext: ModelContext) {
        guard WidgetSnapshotStore.isLiveActivityEnabled,
              liveActivityStatsTask == nil,
              let connection = connections.first(where: { $0.state == .connected }),
              let diagnostics = services(for: connection)?.diagnostics
        else { return }
        if let updated = diagnostics.statsUpdatedAt, Date.now.timeIntervalSince(updated) < 60 { return }
        liveActivityStatsTask = Task { [weak self] in
            await diagnostics.refreshStats()
            guard let self else { return }
            self.liveActivityStatsTask = nil
            let snapshots = self.makeStatusSnapshots(modelContext: modelContext)
            await StatusSurfaceManager.shared.syncWith(snapshots: snapshots)
        }
    }
    #endif

    private func makeStatusSnapshots(modelContext: ModelContext) -> [DeviceWidgetSnapshot] {
        connections.map { connection in
            let profileID = connection.profileID
            let unreadCount = UnreadCounter.alertingUnreadCount(profileID: profileID, modelContext: modelContext)

            let lastMessage = try? UnreadCounter.latestVisible(profileID: profileID, in: modelContext)

            let contactCount = (try? modelContext.fetchCount(
                FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.deviceProfileID == profileID })
            )) ?? 0
            let repeaterTypeRawValue = ContactType.repeater.rawValue
            let repeaterCount = (try? modelContext.fetchCount(
                FetchDescriptor<PersistedContact>(predicate: #Predicate {
                    $0.deviceProfileID == profileID && $0.typeRawValue == repeaterTypeRawValue
                })
            )) ?? 0

            let hourAgo = Date.now.addingTimeInterval(-3600)
            let nodesHeardLastHour = (try? modelContext.fetchCount(
                FetchDescriptor<PersistedContact>(predicate: #Predicate {
                    $0.deviceProfileID == profileID && $0.lastAdvertisement > hourAgo
                })
            )) ?? 0
            let parts = lastMessage.map { messageParts($0, profileID: profileID, modelContext: modelContext) }
            let radio = connection.state == .connected ? services(for: connection)?.diagnostics.radioStats : nil
            let position = connection.selfInfo.flatMap { info in
                info.latitude == 0 && info.longitude == 0 ? nil : (info.latitude, info.longitude)
            }

            return DeviceWidgetSnapshot(
                profileID: profileID,
                displayName: connection.displayName,
                isConnected: connection.state == .connected,
                unreadCount: unreadCount,
                // With App Lock on, message text must not leak onto the Home
                // Screen widget, Lock Screen Live Activity, or Dynamic Island
                // (all fed from this snapshot), which render while locked.
                lastMessagePreview: appLock.isEnabled ? nil : (lastMessage?.imageData != nil ? "📷 Photo" : lastMessage?.text),
                // The actual message timestamp, not "when this snapshot was
                // built" — StatusSurfaceManager picks the multi-device
                // preview to show by comparing this field across
                // snapshots, which is meaningless if every snapshot just
                // says "now" regardless of how old its last message is.
                updatedAt: lastMessage?.receivedAt ?? .distantPast,
                snapshotAt: .now,
                contactCount: contactCount,
                repeaterCount: repeaterCount,
                batteryMillivolts: connection.batteryInfo?.level,
                latitude: position?.0,
                longitude: position?.1,
                // Same App Lock rule as the preview: no message text leaves
                // the app while it's locked.
                lastMessageSender: appLock.isEnabled ? nil : parts?.sender,
                lastMessageConversation: appLock.isEnabled ? nil : parts?.conversation,
                lastMessageKind: lastMessage?.kindRawValue,
                lastMessageBody: appLock.isEnabled ? nil : parts?.body,
                rssi: radio.map { Int($0.lastRSSI) },
                snr: radio?.lastSNR,
                noiseFloor: radio.map { Int($0.noiseFloor) },
                nodesHeardLastHour: nodesHeardLastHour
            )
        }
    }

    /// Who sent `message`, where (channel or room name; nil for a direct
    /// chat) and its text without the "Name: " prefix channel texts carry.
    private func messageParts(
        _ message: PersistedMessage,
        profileID: String,
        modelContext: ModelContext
    ) -> (sender: String?, conversation: String?, body: String) {
        let body = message.imageData != nil ? "📷 Photo" : message.text
        func contactName(keyPrefix: String?) -> String? {
            guard let keyPrefix, !keyPrefix.isEmpty else { return nil }
            let contacts = (try? modelContext.fetch(FetchDescriptor<PersistedContact>(
                predicate: #Predicate { $0.deviceProfileID == profileID }
            ))) ?? []
            return contacts.first { $0.publicKeyHex.lowercased().hasPrefix(keyPrefix.lowercased()) }?.advertisedName
        }
        let you = String(localized: "You")
        switch message.kind {
        case .channel:
            let index = message.channelIndex
            let channelName = index.flatMap { index in
                (try? modelContext.fetch(FetchDescriptor<PersistedChannel>(
                    predicate: #Predicate { $0.deviceProfileID == profileID && $0.index == index }
                )))?.first?.name
            }
            if message.isOutgoing {
                return (you, channelName, body)
            }
            if message.imageData == nil, let claimed = ClaimedChannelSender.parse(from: message.text),
               let colon = message.text.firstIndex(of: ":") {
                let text = message.text[message.text.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
                return (claimed.displayName, channelName, text)
            }
            return (nil, channelName, body)
        case .room:
            let room = contactName(keyPrefix: message.peerPublicKeyHex)
            let author = message.isOutgoing ? you : contactName(keyPrefix: message.roomAuthorPrefixHex)
            return (author, room, body)
        case .direct:
            return (message.isOutgoing ? you : contactName(keyPrefix: message.peerPublicKeyHex), nil, body)
        }
    }

    // MARK: - Connecting

    /// Set synchronously, before the disconnect-and-connect work below ever
    /// suspends, so a second `connect(_:)` call issued a beat after the
    /// first can tell it's been superseded. `DeviceConnection.state` alone
    /// isn't enough for that: calling `connect()` on it doesn't set
    /// `.connecting` synchronously, it stays `.disconnected` until the new
    /// session's event stream comes up — so two `connect(_:)` calls made in
    /// quick succession could both see every other connection as
    /// `.disconnected` and both proceed, leaving two radios connected at
    /// once. Confirmed via code review, not yet hardware-reproduced.
    private var activeConnectionID: DeviceConnection.ID?
    private var removingConnections: Set<DeviceConnection.ID> = []

    func resumeAfterBackground() {
        guard let activeConnectionID else { return }
        connections.first { $0.id == activeConnectionID }?.resumeAfterBackground()
    }

    /// Connects `connection`, first disconnecting every other connection
    /// (regardless of its published state — see `activeConnectionID`
    /// above). Safe to call on a connection that's already
    /// connecting/connected/reconnecting (no-op there beyond making sure it
    /// ends up the sole one). This is the one path every connect flow below
    /// funnels through — see the one-radio-at-a-time note above.
    public func connect(_ connection: DeviceConnection) {
        guard !removingConnections.contains(connection.id),
              connections.contains(where: { $0 === connection }) else { return }
        activeConnectionID = connection.id
        // lastConnectedAt is bumped only once the connection actually
        // reaches .connected (see makeConnection's onConnectionStateChanged)
        // — not here at the start of an attempt. This used to bump eagerly
        // on every connect(_:) call, so tapping Connect on (or auto-
        // retrying) a powered-off node made it outrank a genuinely-
        // connected device for "most recently used," even though the
        // attempt itself never succeeded. Confirmed live: a powered-off
        // T096 kept winning the launch-time auto-connect pick over a
        // tracker that had actually connected, because merely attempting
        // T096 had bumped its timestamp.
        Task {
            for other in connections where other.id != connection.id {
                // Re-checked each step: with three or more devices, a second
                // tap while this loop was mid-way used to keep going and
                // disconnect the newly chosen device too, leaving none up.
                guard activeConnectionID == connection.id else { return }
                // Never disconnect whatever is now the active target.
                guard other.id != activeConnectionID else { continue }
                await other.disconnect()
            }
            // A later connect(_:) call may have already retargeted us while
            // the disconnects above were in flight; only the most recent
            // call should actually start a session.
            guard activeConnectionID == connection.id else { return }
            connection.connect()
        }
    }

    @discardableResult
    public func connectBLE(deviceID: UUID, name: String) -> DeviceConnection {
        let kind = TransportKind.bluetooth(deviceID: deviceID)
        if let existing = connections.first(where: { $0.kind == kind }) {
            connect(existing)
            return existing
        }
        let bleCentral = self.bleCentral
        let connection = makeConnection(
            displayName: name,
            kind: kind,
            makeTransport: { BLETransport(deviceID: deviceID, central: bleCentral) }
        )
        saveProfile(for: connection, markConnected: false)
        connect(connection)
        return connection
    }

    @discardableResult
    public func connectWiFi(host: String, port: UInt16, name: String? = nil) -> DeviceConnection {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = TransportKind.wifi(host: normalizedHost, port: port)
        if let existing = connections.first(where: { $0.kind == kind }) {
            connect(existing)
            return existing
        }
        let displayName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let connection = makeConnection(
            displayName: displayName?.isEmpty == false ? displayName! : "Wi-Fi \(normalizedHost)",
            kind: kind,
            makeTransport: {
                let transport = WiFiTransport()
                await transport.setConnectionInfo(host: normalizedHost, port: port)
                return transport
            }
        )
        saveProfile(for: connection, markConnected: false)
        connect(connection)
        return connection
    }

    #if os(macOS)
    @discardableResult
    public func connectSerial(path: String) -> DeviceConnection {
        let kind = TransportKind.serial(path: path)
        if let existing = connections.first(where: { $0.kind == kind }) {
            connect(existing)
            return existing
        }
        let connection = makeConnection(
            displayName: (path as NSString).lastPathComponent,
            kind: kind,
            makeTransport: { SerialTransport(path: path) }
        )
        saveProfile(for: connection, markConnected: false)
        connect(connection)
        return connection
    }
    #endif

    /// Recreates a saved connection row without treating visibility in the
    /// sidebar as permission to reconnect. A user can therefore keep a
    /// companion remembered and connect it manually later. Returns the
    /// created connection so `launch()` can record it as `preferredConnectionID`
    /// when it's the auto-connect target.
    @discardableResult
    private func restore(_ profile: DeviceProfile) -> DeviceConnection? {
        switch profile.transportRawValue {
        case "ble":
            guard let deviceID = UUID(uuidString: profile.transportAddress) else { return nil }
            let kind = TransportKind.bluetooth(deviceID: deviceID)
            let bleCentral = self.bleCentral
            let connection = makeConnection(
                displayName: profile.displayName,
                kind: kind,
                makeTransport: { BLETransport(deviceID: deviceID, central: bleCentral) }
            )
            return connection
        case "wifi":
            guard let endpoint = wifiEndpoint(from: profile.transportAddress) else { return nil }
            let connection = makeConnection(
                displayName: profile.displayName,
                kind: .wifi(host: endpoint.host, port: endpoint.port),
                makeTransport: {
                    let transport = WiFiTransport()
                    await transport.setConnectionInfo(host: endpoint.host, port: endpoint.port)
                    return transport
                }
            )
            return connection
        #if os(macOS)
        case "serial":
            let path = profile.transportAddress
            let connection = makeConnection(
                displayName: profile.displayName,
                kind: .serial(path: path),
                makeTransport: { SerialTransport(path: path) }
            )
            return connection
        #endif
        default:
            return nil
        }
    }

    /// The node's own name as last reported, per device profile.
    static func lastSelfNameKey(_ profileID: String) -> String { "lastSelfName.\(profileID)" }

    private func makeConnection(
        displayName: String,
        kind: TransportKind,
        makeTransport: @escaping @Sendable () async -> any MeshTransport
    ) -> DeviceConnection {
        let connection = DeviceConnection(displayName: displayName, kind: kind, makeTransport: makeTransport)
        let services = DeviceServices(modelContext: modelContext) { [weak self] in
            #if os(iOS)
            guard let self else { return }
            self.scheduleStatusSurfaceRefresh(modelContext: modelContext)
            #endif
        }
        servicesByConnectionID[connection.id] = services
        services.attachConnection(connection)
        services.diagnostics.routeConnection = connection
        services.messaging.routeConnection = connection
        services.repeaterAdmin.routeConnection = connection
        connection.onNewSession = { [weak self, weak connection] session in
            // Bail if the hub has gone; `self` itself isn't needed.
            guard self != nil, let connection else { return }
            // Messages the node has queued can arrive while the session is
            // still starting, before selfInfo has been read, and were then
            // checked for mentions against an empty name. The name from the
            // last connection covers that window.
            services.attach(
                session: session,
                deviceProfileID: connection.profileID,
                selfName: connection.selfInfo?.name
                    ?? UserDefaults.standard.string(forKey: Self.lastSelfNameKey(connection.profileID)) ?? ""
            )
        }
        connection.onSelfInfoUpdated = { [weak connection] selfInfo in
            services.updateSelfDisplayName(selfInfo.name)
            if let connection {
                UserDefaults.standard.set(selfInfo.name, forKey: Self.lastSelfNameKey(connection.profileID))
            }
        }
        connection.onConnectionStateChanged = { [weak self] conn, state in
            guard let self else { return }
            RouteHistory.shared.setConnected(state == .connected, profile: conn.profileID)
            if state == .connected {
                self.saveProfile(for: conn, markConnected: true)
            }
            self.refreshStatusSurfaces(modelContext: self.modelContext, force: true)
        }
        let id = connection.id
        connection.onUserDisconnect = { [weak self] in
            guard let self else { return }
            // A user can disconnect while connect(_:) awaits another radio.
            if self.activeConnectionID == id { self.activeConnectionID = nil }
            if case let .bluetooth(deviceID) = kind {
                self.bleCentral.stopKeepingAlive(deviceID)
            }
        }
        if case let .bluetooth(deviceID) = kind {
            bleCentral.setLinkHandler(for: deviceID) { [weak self, weak connection] in
                guard self?.activeConnectionID == id else { return }
                connection?.linkBecameAvailable()
            }
        }
        connections.append(connection)
        return connection
    }

    /// Renames a connection everywhere the name is shown: the live
    /// `DeviceConnection` (sidebar, workspace title, widgets) and the saved
    /// `DeviceProfile` so the name survives relaunch. Called after the
    /// on-device name write succeeds — the device itself already carries
    /// the new advertised name at that point.
    public func rename(_ connection: DeviceConnection, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        connection.displayName = trimmed
        let profileID = connection.profileID
        let descriptor = FetchDescriptor<DeviceProfile>(predicate: #Predicate { $0.id == profileID })
        if let profile = try? modelContext.fetch(descriptor).first {
            profile.displayName = trimmed
            try? modelContext.save()
        }
        refreshStatusSurfaces(modelContext: modelContext, force: true)
    }

    /// `markConnected` is true only when the connection actually reached
    /// `.connected`. Adding a device used to save it with lastConnectedAt =
    /// now (and bump an existing profile), so a node that never connected
    /// could outrank a genuinely connected one in launch's auto-connect pick:
    /// the same bug connect(_:)'s comment describes as fixed.
    private func saveProfile(for connection: DeviceConnection, markConnected: Bool) {
        let profileID = connection.profileID
        let descriptor = FetchDescriptor<DeviceProfile>(predicate: #Predicate { $0.id == profileID })
        let transportRawValue: String
        let transportAddress: String
        switch connection.kind {
        case let .bluetooth(deviceID):
            transportRawValue = "ble"
            transportAddress = deviceID.uuidString
        case let .wifi(host, port):
            transportRawValue = "wifi"
            transportAddress = "\(host)|\(port)"
        #if os(macOS)
        case let .serial(path):
            transportRawValue = "serial"
            transportAddress = path
        #endif
        }
        if let existing = try? modelContext.fetch(descriptor).first {
            if markConnected { existing.lastConnectedAt = .now }
        } else {
            let profile = DeviceProfile(
                id: profileID,
                displayName: connection.displayName,
                transportRawValue: transportRawValue,
                transportAddress: transportAddress,
                lastConnectedAt: markConnected ? .now : .distantPast
            )
            modelContext.insert(profile)
        }
        try? modelContext.save()
    }

    public func autoConnectOnLaunch(for connection: DeviceConnection) -> Bool {
        let profileID = connection.profileID
        let descriptor = FetchDescriptor<DeviceProfile>(predicate: #Predicate { $0.id == profileID })
        return (try? modelContext.fetch(descriptor))?.first?.autoConnectOnLaunch ?? true
    }

    public func setAutoConnectOnLaunch(_ enabled: Bool, for connection: DeviceConnection) {
        let profileID = connection.profileID
        let descriptor = FetchDescriptor<DeviceProfile>(predicate: #Predicate { $0.id == profileID })
        guard let profile = (try? modelContext.fetch(descriptor))?.first else {
            saveProfile(for: connection, markConnected: false)
            return
        }
        profile.autoConnectOnLaunch = enabled
        try? modelContext.save()
    }

    private func wifiEndpoint(from storedAddress: String) -> (host: String, port: UInt16)? {
        guard let separator = storedAddress.lastIndex(of: "|") else { return nil }
        let host = String(storedAddress[..<separator])
        let portText = storedAddress[storedAddress.index(after: separator)...]
        guard !host.isEmpty, let port = UInt16(portText) else { return nil }
        return (host, port)
    }

    public func remove(_ connection: DeviceConnection) {
        guard connections.contains(where: { $0 === connection }),
              removingConnections.insert(connection.id).inserted else { return }
        let profileID = connection.profileID
        Task {
            defer { removingConnections.remove(connection.id) }
            await connection.disconnect()
            guard connections.contains(where: { $0 === connection }) else { return }
            if case let .bluetooth(deviceID) = connection.kind {
                bleCentral.removeLinkHandler(for: deviceID)
            }
            connection.onNewSession = nil
            connection.onSelfInfoUpdated = nil
            connection.onConnectionStateChanged = nil
            connection.onUserDisconnect = nil
            connection.onSessionStopped = nil
            RouteHistory.shared.setLocation(false, profile: profileID)
            RouteHistory.shared.clear(profile: profileID)
            connections.removeAll { $0.id == connection.id }
            servicesByConnectionID.removeValue(forKey: connection.id)?.detach()
            let descriptor = FetchDescriptor<DeviceProfile>(predicate: #Predicate { $0.id == profileID })
            if let profile = try? modelContext.fetch(descriptor).first {
                modelContext.delete(profile)
            }
            // Removing a device used to leave every PersistedContact,
            // PersistedChannel, PersistedMessage, and MutedPeer row scoped
            // to it sitting in the store forever — only the DeviceProfile
            // itself was deleted. Confirmed live: after removing a real
            // device, its 365 contacts and 26 channels were still in the
            // database, orphaned under a profileID no device pointed to
            // anymore. Besides wasted storage, "Remove Device" reads as
            // "forget this device," not "forget it but keep everything it
            // ever told me" — clean up everything else it owns too.
            let messagesDescriptor = FetchDescriptor<PersistedMessage>(
                predicate: #Predicate { $0.deviceProfileID == profileID }
            )
            // Messages are deleted row by row so their reactions cascade;
            // everything else is a batch delete in the store, instead of
            // loading every row into memory first.
            deleteAll((try? modelContext.fetch(messagesDescriptor)) ?? [])
            try? modelContext.delete(model: PersistedContact.self, where: #Predicate { $0.deviceProfileID == profileID })
            try? modelContext.delete(model: PersistedChannel.self, where: #Predicate { $0.deviceProfileID == profileID })
            try? modelContext.delete(model: MutedPeer.self, where: #Predicate { $0.deviceProfileID == profileID })
            try? modelContext.delete(model: MapWaypoint.self, where: #Predicate { $0.deviceProfileID == profileID })
            try? modelContext.delete(model: LocationTrackPoint.self, where: #Predicate { $0.deviceProfileID == profileID })
            // Also everything added since the list above was written. The
            // GPS heatmap and RX packet log are the privacy-relevant ones
            // (location history and who was heard where); the rest came
            // back if the same device was re-added.
            try? modelContext.delete(model: HeatmapSample.self, where: #Predicate { $0.deviceProfileID == profileID })
            try? modelContext.delete(model: PersistedRxLogEntry.self, where: #Predicate { $0.deviceProfileID == profileID })
            try? modelContext.delete(model: ScheduledMessage.self, where: #Predicate { $0.deviceProfileID == profileID })
            try? modelContext.delete(model: ConversationFlag.self, where: #Predicate { $0.deviceProfileID == profileID })
            try? modelContext.delete(model: MECPIncident.self, where: #Predicate { $0.deviceProfileID == profileID })
            try? modelContext.delete(model: ChannelSenderFilter.self, where: #Predicate { $0.deviceProfileID == profileID })
            try? modelContext.delete(model: ChannelSenderWatch.self, where: #Predicate { $0.deviceProfileID == profileID })
            try? modelContext.save()
        }
    }

    /// Deletes every row of `Model` scoped to `profileID`. SwiftData's
    /// `#Predicate` macro needs a concrete type at the call site, so it
    /// can't be written once generically across PersistedContact /
    /// PersistedChannel / PersistedMessage / MutedPeer — they're
    /// unrelated model classes that happen to share a `deviceProfileID`
    /// property, not a common supertype `#Predicate` can key into. Each
    /// caller below supplies its own concrete fetch instead.
    private func deleteAll<Model: PersistentModel>(_ models: [Model]) {
        for model in models { modelContext.delete(model) }
    }

    // MARK: - Notifications

    private func handleQuickReply(_ info: MessageNotificationInfo, text: String) {
        guard
            let connection = connections.first(where: { $0.profileID == info.deviceProfileID }),
            let services = services(for: connection)
        else { return }
        if let channelIndex = info.channelIndex {
            _ = services.messaging.sendChannel(text: text, channelIndex: channelIndex)
        } else if let peerHex = info.peerPublicKeyHex {
            // Hoisted to a local like every other #Predicate in the app —
            // a key path on a captured struct (`info.deviceProfileID`)
            // inside the macro is not reliably translatable.
            let profileID = info.deviceProfileID
            let descriptor = FetchDescriptor<PersistedContact>(
                predicate: #Predicate { $0.publicKeyHex == peerHex && $0.deviceProfileID == profileID }
            )
            if let contact = try? modelContext.fetch(descriptor).first {
                if info.threadID.hasPrefix("room:") {
                    _ = services.messaging.sendRoom(text: text, toRoom: contact)
                } else {
                    _ = services.messaging.sendDirect(text: text, toContact: contact)
                }
            }
        }
    }

    /// "Mark as Read" was registered as a notification action and shown to
    /// the user, but its response fell through to `default: break` in
    /// `NotificationManager.handle` — nothing ever updated the message's
    /// `isRead` flag or the unread-count surfaces. `PersistedMessage
    /// .threadID` is computed, not stored, so it can't go inside a
    /// SwiftData `#Predicate`; fetch this profile's unread incoming rows
    /// (a small set) and filter on `threadID` in plain Swift instead.
    private func handleMarkAsRead(_ info: MessageNotificationInfo) {
        markThreadRead(profileID: info.deviceProfileID, threadID: info.threadID)
    }

    /// Marks every unread incoming message in a thread as read and refreshes
    /// the unread surfaces (badge, widgets, watch). Used by the notification
    /// action and by the watch when a thread is opened there.
    @discardableResult
    func markThreadRead(profileID: String, threadID: String) -> Bool {
        guard
            let connection = connections.first(where: { $0.profileID == profileID }),
            let services = services(for: connection)
        else { return false }
        guard (try? UnreadCounter.markThreadRead(profileID: profileID, threadID: threadID, in: modelContext)) == true
        else { return false }
        services.messaging.statusSurfaceDidChange()
        NotificationCenter.default.post(name: .swiftMeshReadThroughEnd, object: profileID)
        return true
    }

    /// Resends an outgoing message on the connected device (the watch's
    /// tap-to-retry on a failed message).
    func retryMessage(id: UUID) async -> Bool {
        guard let connection = connections.first(where: { $0.state == .connected }),
              let services = services(for: connection) else { return false }
        let profileID = connection.profileID
        let descriptor = FetchDescriptor<PersistedMessage>(predicate: #Predicate<PersistedMessage> {
            $0.id == id && $0.deviceProfileID == profileID
        })
        guard let message = try? modelContext.fetch(descriptor).first, message.isOutgoing,
              message.deliveryStatus == .failed else { return false }
        let context = modelContext
        let result = await services.messaging.retry(message) { hex in
            guard let contact = try? context.fetch(FetchDescriptor<PersistedContact>(predicate: #Predicate {
                $0.deviceProfileID == profileID && $0.publicKeyHex == hex
            })).first else { return nil }
            if message.kind == .room && !services.repeaterAdmin.canPost(toRoom: contact) { return nil }
            return contact
        }
        return result.wasQueued
    }
}
