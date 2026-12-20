// Modified 2026-12-20 by BubbleHead Designs for source distribution (support mailbox substitution).
//
//  AppSettingsView.swift
//  SwiftMesh
//
//  App-wide settings: theme, haptics, accessibility note, and
//  acknowledgements (crediting the vendored MIT-licensed MeshCore package —
//  see Packages/MeshCore/VENDORED.md).
//

import SwiftUI
import SwiftData
#if os(iOS)
import WidgetKit
import ActivityKit
import MessageUI
#endif

enum AppColorScheme: String, CaseIterable, Hashable {
    case system, light, dark
    var label: String { rawValue.capitalized }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// The groups the Settings sections are split into, shown as a segmented
/// control at the top instead of one long list.
private enum SettingsGroup: String, CaseIterable, Identifiable {
    case general = "General"
    case data = "Data"
    case integrations = "Integrations"
    case securityAndAbout = "Security & About"

    var id: Self { self }
    // Literals so the build extracts them into the String Catalog (see
    // DeviceSettingsGroup.title).
    var title: LocalizedStringKey {
        switch self {
        case .general: "General"
        case .data: "Data"
        case .integrations: "Integrations"
        // "Security & About" was cut off to "Security &…" on iPhone, the
        // fourth label in a segmented control. App Lock is still the first
        // section in this group, and Settings search finds it.
        case .securityAndAbout: "About"
        }
    }

    /// Mac Settings tabs have room for the full name.
    var macTitle: LocalizedStringKey {
        switch self {
        case .general: "General"
        case .data: "Data"
        case .integrations: "Integrations"
        case .securityAndAbout: "Security & About"
        }
    }

    var macSymbol: String {
        switch self {
        case .general: "gearshape"
        case .data: "externaldrive"
        case .integrations: "puzzlepiece.extension"
        case .securityAndAbout: "lock.shield"
        }
    }
}

/// One searchable setting. Kept beside the views it describes; when a setting
/// is added, renamed or moved between groups, update its entry here too.
private struct SettingsSearchEntry: Identifiable {
    let title: LocalizedStringResource
    let section: LocalizedStringResource
    let group: SettingsGroup
    /// Extra words people might search for that aren't in the title.
    var keywords: String = ""

    var id: String { "\(group.rawValue)/\(String(localized: section))/\(String(localized: title))" }

    static func matches(_ query: String) -> [SettingsSearchEntry] {
        let terms = query.lowercased().split(separator: " ").map(String.init)
        guard !terms.isEmpty else { return [] }
        return all.filter { entry in
            let haystack = [String(localized: entry.title), String(localized: entry.section), entry.keywords]
                .joined(separator: " ")
                .lowercased()
            return terms.allSatisfy { haystack.contains($0) }
        }
    }

    static let all: [SettingsSearchEntry] = [
        .init(title: "Theme", section: "Appearance", group: .general, keywords: "dark light mode"),
        .init(title: "Node Colors", section: "Appearance", group: .general, keywords: "repeater room companion avatar colour"),
        .init(title: "Dashboard Background", section: "Appearance", group: .general, keywords: "wallpaper photo gradient color colour"),
        .init(title: "Accent Color", section: "Appearance", group: .general, keywords: "colour tint"),
        .init(title: "Message Notifications", section: "Notifications & Feedback", group: .general, keywords: "alerts"),
        .init(title: "Message Automations", section: "Notifications & Feedback", group: .general, keywords: "trigger rule shortcut alert node posts when"),
        .init(title: "Haptics & Sounds", section: "Notifications & Feedback", group: .general, keywords: "vibration vibrate sound"),
        .init(title: "Max reconnect interval", section: "Notifications & Feedback", group: .general, keywords: "bluetooth connection retry backoff"),
        .init(title: "Always Auto-Scroll to New Messages", section: "Chats", group: .general, keywords: "scroll"),
        .init(title: "Show Path Under Messages", section: "Chats", group: .general, keywords: "hops route"),
        .init(title: "Observed repeater ID", section: "Chats", group: .general, keywords: "repeats bytes"),
        .init(title: "Channel Sender Rules", section: "Chats", group: .general, keywords: "ignore hide watch filter"),
        .init(title: "Keyword Filters", section: "Chats", group: .general, keywords: "hide mute words spam block filter"),
        .init(title: "Link Safety", section: "Chats", group: .general, keywords: "malware phishing block domain url"),
        .init(title: "Location", section: "Quick Reply", group: .general, keywords: "ack label"),
        .init(title: "Signal (SNR and RSSI)", section: "Quick Reply", group: .general, keywords: "ack"),
        .init(title: "Hop Count", section: "Quick Reply", group: .general, keywords: "ack hops"),
        .init(title: "Time Received", section: "Quick Reply", group: .general, keywords: "ack"),
        .init(title: "Reopen Offline Map Automatically", section: "Map", group: .general, keywords: "offline pack mbtiles"),
        .init(title: "Home Screen Widget", section: "Widgets & Live Status", group: .general, keywords: "widget"),
        .init(title: "Live Activities", section: "Widgets & Live Status", group: .general, keywords: "lock screen"),
        .init(title: "Dynamic Island", section: "Widgets & Live Status", group: .general, keywords: "live activity"),
        .init(title: "Manage Storage", section: "Storage & Log Retention", group: .data, keywords: "messages cleanup images attachments usage"),
        .init(title: "Max local log file size", section: "Storage & Log Retention", group: .data, keywords: "storage logs"),
        .init(title: "Clear Stored Logs", section: "Storage & Log Retention", group: .data, keywords: "delete logs"),
        .init(title: "Export App Backup", section: "Data Management", group: .data, keywords: "backup save"),
        .init(title: "Restore App Backup", section: "Data Management", group: .data, keywords: "backup import"),
        .init(title: "Export Roster", section: "Contacts & Companion Transfer", group: .data, keywords: "contacts transfer"),
        .init(title: "Import Roster", section: "Contacts & Companion Transfer", group: .data, keywords: "contacts transfer"),
        .init(title: "Prepare Nearby Share", section: "Contacts & Companion Transfer", group: .data, keywords: "airdrop contacts"),
        .init(title: "Enable Siri and on-device analysis", section: "Mesh Analysis", group: .integrations, keywords: "ai shortcuts"),
        .init(title: "Mesh Analyzer Chat", section: "Mesh Analysis", group: .integrations, keywords: "ai"),
        .init(title: "Publish Status to MQTT", section: "MQTT (Home Assistant)", group: .integrations, keywords: "mqtt broker"),
        .init(title: "Home Assistant Discovery", section: "MQTT (Home Assistant)", group: .integrations, keywords: "mqtt"),
        .init(title: "Public Broker Credentials", section: "MeshCore MQTT Network", group: .integrations, keywords: "mqtt broker letsmesh meshmapper meshomatic waev observer"),
        .init(title: "Share Heard Packets", section: "MeshCore MQTT Network", group: .integrations, keywords: "mqtt observer uplink packet logger coverage"),
        .init(title: "TAK Gateway", section: "TAK Gateway", group: .integrations, keywords: "atak wintak cot"),
        .init(title: "App Lock (Face ID / Touch ID)", section: "App Security", group: .securityAndAbout, keywords: "lock passcode biometric"),
        .init(title: "Disable All AI Features", section: "App Security", group: .securityAndAbout, keywords: "ai privacy"),
        .init(title: "Report a Problem", section: "About", group: .securityAndAbout, keywords: "bug feedback support log"),
    ] + platformEntries

    /// Settings that only exist on one platform.
    private static var platformEntries: [SettingsSearchEntry] {
        #if os(macOS)
        [.init(title: "Enable Local API", section: "Local API", group: .integrations, keywords: "http token")]
        #else
        []
        #endif
    }
}

struct AppSettingsView: View {
    @State private var group: SettingsGroup = .general
    @State private var searchText = ""

    private static let acknowledgementText = "Built on the MeshCore companion-protocol library from MeshCore One (Avi0n/MeshCoreOne), MIT licensed. SwiftMesh itself is GPL-3.0."
    private static let meshCoreOneURL = URL(string: "https://github.com/Avi0n/MeshCoreOne")!

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var pendingProblemReport: ProblemReport?
    // Not @Environment(DeviceHub.self) — see DeviceHub.shared's doc comment:
    // that lookup fatal-errors when this view is evaluated as a sheet
    // presented from ConnectionStatusBar's menu. Force-unwrapped because
    // AppSettingsView is only ever reachable once RootView itself is
    // rendering, which SwiftMeshApp gates on hub already existing.
    private var hub: DeviceHub { DeviceHub.shared! }
    private let actionToast = ActionToastCenter.shared
    @Environment(\.modelContext) private var modelContext
    @AppStorage("colorSchemeOverride") private var colorSchemeRaw = AppColorScheme.system.rawValue
    @AppStorage(AppAccent.storageKey) private var accentColorName = AppAccent.defaultName
    @AppStorage("hapticsEnabled") private var hapticsEnabled = true
    @AppStorage("notificationsEnabled") private var notificationsEnabled = true
    @AppStorage("maxReconnectIntervalSeconds") private var maxReconnectIntervalSeconds = 300
    @AppStorage("showPathUnderMessages") private var showPathUnderMessages = false
    @AppStorage("alwaysAutoScrollToLatest") private var alwaysAutoScrollToLatest = false
    @AppStorage(QuickReplyOptions.includeLocationKey) private var quickReplyIncludeLocation = true
    @AppStorage(QuickReplyOptions.includeSignalKey) private var quickReplyIncludeSignal = true
    @AppStorage(QuickReplyOptions.includeHopsKey) private var quickReplyIncludeHops = true
    @AppStorage(QuickReplyOptions.includeTimeKey) private var quickReplyIncludeTime = true
    @AppStorage(QuickReplyOptions.locationLabelKey) private var quickReplyLocationLabel = ""
    @AppStorage("mqttStrictWSFrames") private var strictWebSocketFrames = false
    @AppStorage("observedRepeaterIDByteCount") private var observedRepeaterIDByteCount = 2
    @AppStorage("mapPrefersOfflineOnLaunch") private var mapPrefersOfflineOnLaunch = true
    @AppStorage("showMECPButtonInChat") private var showMECPButtonInChat = false
    @AppStorage(LinkPreviewFetcher.loadsReceivedPreviewsKey) private var loadsReceivedLinkPreviews = false
    @AppStorage(WidgetSnapshotStore.widgetsEnabledKey) private var isWidgetSurfaceEnabled = true
    @AppStorage(WidgetSnapshotStore.liveActivitiesEnabledKey) private var isLiveActivitySurfaceEnabled = false
    @AppStorage(MeshLogStorage.maxFileSizeMBKey) private var meshLogMaxSizeMB = MeshLogStorage.defaultMaxFileSizeMB
    @AppStorage(MeshLogStorage.siriAnalysisEnabledKey) private var siriAnalysisEnabled = false
    #if os(iOS)
    @FocusState private var mqttPortFieldFocused: Bool
    #endif
    @State private var showingClearLogsConfirmation = false
    @State private var meshAnalysis: MeshLogAnalysis?
    @State private var isAnalyzingMeshLogs = false
    @State private var showingStorage = false
    @State private var exportAfterStorage = false
    @State private var promptingForBackupPassword = false
    @State private var encryptedImport: Data?
    @State private var completedBackup: Data?
    @State private var backupDocument = SwiftMeshBackupDocument()
    @State private var showingBackupExporter = false
    @State private var showingBackupImporter = false
    @State private var rosterDocument = SwiftMeshRosterDocument()
    @State private var showingRosterExporter = false
    @State private var showingRosterImporter = false
    @State private var rosterProfileID = ""
    @State private var rosterShareURL: URL?
    @State private var rosterIncludesPrivateChannelKeys = false
    @State private var pendingRosterImportData: Data?
    @State private var pendingRosterImportSummary = ""
    @State private var pendingRestoreData: Data?
    @State private var restoreSummary = ""
    @State private var showingRestoreConfirmation = false
    @State private var mqttEnabled = MQTTSettingsStore.isEnabled
    @State private var mqttHost = MQTTSettingsStore.host
    @State private var mqttPort = String(MQTTSettingsStore.port)
    @State private var mqttUseTLS = MQTTSettingsStore.useTLS
    @State private var mqttUsername = MQTTSettingsStore.username
    @State private var mqttPassword = MQTTSettingsStore.password
    @State private var mqttTopicPrefix = MQTTSettingsStore.topicPrefix
    @State private var mqttHomeAssistantDiscovery = MQTTSettingsStore.homeAssistantDiscovery
    @State private var meshCoreBrokerPreset = MeshCoreBrokerSettingsStore.preset
    @State private var meshCoreBrokerCustomHost = MeshCoreBrokerSettingsStore.customHost
    @State private var meshCoreBrokerCustomPort = String(MeshCoreBrokerSettingsStore.customPort)
    @State private var meshCoreBrokerCustomWSPath = MeshCoreBrokerSettingsStore.customWSPath
    @State private var meshCoreBrokerToken = MeshCoreBrokerSettingsStore.deviceSigningToken
    @State private var meshCoreBrokerSignsWithNode = MeshCoreBrokerSettingsStore.signsTokenWithNode
    @State private var meshCoreBrokerIsTesting = false
    @State private var meshCoreBrokerTestError: String?
    @State private var meshCoreBrokerTestSucceeded = false
    @State private var meshCoreUplinkEnabled = MeshCoreBrokerSettingsStore.uplinkEnabled
    @State private var meshCoreUplinkIATA = MeshCoreBrokerSettingsStore.iataCode
    @State private var takGatewayEnabled = TAKGatewaySettingsStore.isEnabled
    @State private var takGatewayRelayPositions = TAKGatewaySettingsStore.relayPositions
    @State private var takGatewayOwnCallsign = TAKGatewaySettingsStore.ownCallsign
    @State private var takGatewayUDPEnabled = TAKGatewaySettingsStore.udpEnabled
    @State private var takGatewayUDPHost = TAKGatewaySettingsStore.udpHost
    @State private var takGatewayUDPPort = String(TAKGatewaySettingsStore.udpPort)
    @State private var takGatewayServerEnabled = TAKGatewaySettingsStore.takServerEnabled
    @State private var takGatewayServerHost = TAKGatewaySettingsStore.takServerHost
    @State private var takGatewayServerPort = String(TAKGatewaySettingsStore.takServerPort)
    @State private var takGatewayServerUseTLS = TAKGatewaySettingsStore.takServerUseTLS
    #if os(macOS)
    @AppStorage(LocalAPIServer.metricsPreference) private var shareTelemetryMetrics = false
    @State private var localAPIEnabled = LocalAPISettingsStore.isEnabled
    @State private var localAPIPort = String(LocalAPISettingsStore.port)
    @State private var localAPIAllowLAN = LocalAPISettingsStore.allowLANAccess
    @State private var localAPIToken = LocalAPISettingsStore.token
    #endif
    #if os(iOS)
    @State private var liveActivitiesSupported = ActivityAuthorizationInfo().areActivitiesEnabled
    #endif

    var body: some View {
        observedSettings
            // Settings presents as a sheet, which covers RootView's toast
            // overlay — render toasts on this surface too.
            .actionToastSurface()
    }

    @ViewBuilder
    private var settingsNavigation: some View {
        #if os(macOS)
        macSettingsTabs
        #else
        NavigationStack {
            settingsList
        }
        #endif
    }

    #if os(macOS)
    /// The Mac Settings window (SwiftMesh > Settings…, ⌘,): one toolbar tab
    /// per group, like other Mac apps, instead of the iPhone sheet's
    /// segmented control and Done button.
    private var macSettingsTabs: some View {
        TabView(selection: $group) {
            ForEach(SettingsGroup.allCases) { tabGroup in
                NavigationStack {
                    Form { groupSections(tabGroup) }
                        .formStyle(.grouped)
                }
                .tabItem { Label(tabGroup.macTitle, systemImage: tabGroup.macSymbol) }
                .tag(tabGroup)
            }
        }
        .frame(minWidth: 620, idealWidth: 680, minHeight: 560, idealHeight: 680)
    }
    #endif

    private var settingsList: some View {
        List {
            if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                selectedGroupSections
            } else {
                searchResults
            }
        }
        .floatingBar(edge: .top) {
            if searchText.isEmpty { groupPicker }
        }
        .searchable(text: $searchText, prompt: Text("Search Settings"))
        .navigationTitle("Settings")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
        }
    }

    private var settingsWithDialogs: some View {
        settingsNavigation
            .confirmationDialog("Clear stored logs?", isPresented: $showingClearLogsConfirmation, titleVisibility: .visible) {
                Button("Clear Logs", role: .destructive, action: clearLogs)
            } message: {
                Text("This removes retained companion-node and repeater history from this device. The currently visible logs will be cleared too.")
            }
            .confirmationDialog("Replace app data?", isPresented: $showingRestoreConfirmation, titleVisibility: .visible) {
                Button("Cancel", role: .cancel) { pendingRestoreData = nil }
                Button("Replace with Backup", role: .destructive, action: restoreBackup)
            } message: {
                Text("\(restoreSummary) This replaces the current SwiftMesh app data on this device. Connected radios will not be changed until you reopen the app.")
            }
            #if os(iOS)
            .sheet(item: $pendingProblemReport) { report in
                MailComposeView(report: report)
            }
            #endif
    }

    private var settingsWithBackupTransfer: some View {
        settingsWithDialogs
            .sheet(isPresented: $promptingForBackupPassword, onDismiss: finishBackupPassword) {
                BackupPasswordSheet(encryptedFile: encryptedImport) { data in
                    if encryptedImport != nil {
                        restoreSummary = try AppBackupService.summary(for: data)
                    }
                    completedBackup = data
                }
            }
            .fileExporter(
                isPresented: $showingBackupExporter,
                document: backupDocument,
                contentType: .swiftMeshBackup,
                defaultFilename: "SwiftMesh Backup \(Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()))",
                onCompletion: handleBackupExport
            )
            .fileImporter(
                isPresented: $showingBackupImporter,
                allowedContentTypes: [.swiftMeshBackup, .json],
                onCompletion: handleBackupImport
            )
            .fileExporter(
                isPresented: $showingRosterExporter,
                document: rosterDocument,
                contentType: .swiftMeshRoster,
                defaultFilename: "SwiftMesh Roster \(Date.now.formatted(.iso8601.year().month().day()))",
                onCompletion: handleRosterExport
            )
            .fileImporter(
                isPresented: $showingRosterImporter,
                allowedContentTypes: [.swiftMeshRoster, .json],
                onCompletion: handleRosterImport
            )
    }

    private var startedSettings: some View {
        settingsWithBackupTransfer
            .onAppear(perform: configureSettings)
            .onChange(of: meshLogMaxSizeMB) {
                PersistentLogStore.trimAllKnownLogFiles()
                actionToast.show("Log retention limit updated")
            }
            .onChange(of: colorSchemeRaw) {
                actionToast.show("Theme updated")
            }
            .onChange(of: accentColorName) {
                actionToast.show("Accent color updated")
            }
            .onChange(of: notificationsEnabled) {
                actionToast.show("Notification preference updated")
            }
            .onChange(of: maxReconnectIntervalSeconds) {
                actionToast.show("Reconnect interval updated")
            }
    }

    private var observedSettings: some View {
        startedSettings
            .onChange(of: showPathUnderMessages) {
                actionToast.show("Chat display preference updated")
            }
            .onChange(of: hapticsEnabled) {
                actionToast.show("Haptics preference updated")
            }
            .onChange(of: mapPrefersOfflineOnLaunch) {
                actionToast.show("Map preference updated")
            }
            .onChange(of: siriAnalysisEnabled) { _, enabled in
                actionToast.show(enabled ? "Siri analysis enabled" : "Siri analysis disabled")
            }
            .onChange(of: isWidgetSurfaceEnabled) { _, enabled in handleWidgetSurfaceChange(enabled) }
            .onChange(of: isLiveActivitySurfaceEnabled) { _, enabled in handleLiveActivitySurfaceChange(enabled) }
    }

    private func configureSettings() {
        if rosterProfileID.isEmpty { rosterProfileID = hub.connections.first?.profileID ?? "" }
        WidgetSnapshotStore.setFeatureEnabled(isWidgetSurfaceEnabled, forKey: WidgetSnapshotStore.widgetsEnabledKey)
        WidgetSnapshotStore.setFeatureEnabled(isLiveActivitySurfaceEnabled, forKey: WidgetSnapshotStore.liveActivitiesEnabledKey)
        if !isWidgetSurfaceEnabled { WidgetSnapshotStore.clear() }
        PersistentLogStore.trimAllKnownLogFiles()
        #if os(iOS)
        liveActivitiesSupported = ActivityAuthorizationInfo().areActivitiesEnabled
        WidgetCenter.shared.reloadAllTimelines()
        if isLiveActivitySurfaceEnabled { refreshLiveActivity() }
        #endif
    }

    private func clearLogs() {
        hub.clearLocalLogs()
        actionToast.show("Stored logs cleared")
    }

    private func finishBackupPassword() {
        defer {
            encryptedImport = nil
            completedBackup = nil
        }
        guard let completedBackup else { return }
        if encryptedImport != nil {
            pendingRestoreData = completedBackup
            showingRestoreConfirmation = true
        } else {
            backupDocument = SwiftMeshBackupDocument(data: completedBackup)
            showingBackupExporter = true
        }
    }

    private func restoreBackup() {
        guard let pendingRestoreData else { return }
        defer { self.pendingRestoreData = nil }
        do {
            try AppBackupService.restore(pendingRestoreData, into: modelContext)
            actionToast.show("App backup restored. Reopen the app to reconnect restored devices.")
        } catch {
            actionToast.show("Could not restore backup: \(error.localizedDescription)")
        }
    }

    private func handleBackupExport(_ result: Result<URL, Error>) {
        switch result {
        case .success:
            actionToast.show("App backup exported")
        case .failure(let error):
            actionToast.show("Could not export backup: \(error.localizedDescription)")
        }
    }

    private func handleBackupImport(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            if BackupEnvelope.isEncrypted(data) {
                encryptedImport = data
                promptingForBackupPassword = true
                return
            }
            restoreSummary = try AppBackupService.summary(for: data)
            pendingRestoreData = data
            showingRestoreConfirmation = true
        } catch {
            actionToast.show("Could not open backup: \(error.localizedDescription)")
        }
    }

    private func exportRoster() {
        guard !rosterProfileID.isEmpty else {
            actionToast.show("Choose a connected companion first")
            return
        }
        do {
            rosterDocument = try RosterTransferService.makeDocument(
                for: rosterProfileID, includePrivateChannelKeys: rosterIncludesPrivateChannelKeys, context: modelContext
            )
            showingRosterExporter = true
        } catch {
            actionToast.show("Could not create roster: \(error.localizedDescription)")
        }
    }

    private func handleRosterExport(_ result: Result<URL, Error>) {
        switch result {
        case .success:
            actionToast.show("Roster exported")
        case let .failure(error):
            actionToast.show("Could not export roster: \(error.localizedDescription)")
        }
    }

    private func prepareRosterShare() {
        guard !rosterProfileID.isEmpty else {
            actionToast.show("Choose a connected companion first")
            return
        }
        do {
            let document = try RosterTransferService.makeDocument(
                for: rosterProfileID, includePrivateChannelKeys: rosterIncludesPrivateChannelKeys, context: modelContext
            )
            removeRosterShareFile()
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftMesh-Roster.roster")
            try document.data.write(to: url, options: .atomic)
            rosterShareURL = url
            actionToast.show("Roster is ready to share")
        } catch {
            actionToast.show("Could not prepare roster: \(error.localizedDescription)")
        }
    }

    /// The share file can contain private channel keys (when opted in), so
    /// it's removed as soon as Settings goes away or a new one is prepared,
    /// rather than left in the temp directory indefinitely.
    private func removeRosterShareFile() {
        if let rosterShareURL {
            try? FileManager.default.removeItem(at: rosterShareURL)
        }
        rosterShareURL = nil
    }

    private func handleRosterImport(_ result: Result<URL, Error>) {
        guard !rosterProfileID.isEmpty else {
            actionToast.show("Choose a connected companion first")
            return
        }
        do {
            let url = try result.get()
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let preview = try RosterTransferService.preview(data, into: rosterProfileID, context: modelContext)
            pendingRosterImportSummary = preview.summary
            pendingRosterImportData = data
        } catch {
            actionToast.show("Could not read roster: \(error.localizedDescription)")
        }
    }

    private func confirmRosterImport() {
        guard let data = pendingRosterImportData else { return }
        pendingRosterImportData = nil
        do {
            let imported = try RosterTransferService.importRoster(data, into: rosterProfileID, context: modelContext)
            actionToast.show("Added \(imported.contactCount) contacts and \(imported.channelCount) channels")
        } catch {
            actionToast.show("Could not import roster: \(error.localizedDescription)")
        }
    }

    private func handleWidgetSurfaceChange(_ newValue: Bool) {
        WidgetSnapshotStore.setFeatureEnabled(newValue, forKey: WidgetSnapshotStore.widgetsEnabledKey)
        actionToast.show(newValue ? "Home Screen Widget enabled" : "Home Screen Widget disabled")
        #if os(iOS)
        if !newValue { WidgetSnapshotStore.clear() }
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    private func handleLiveActivitySurfaceChange(_ newValue: Bool) {
        WidgetSnapshotStore.setFeatureEnabled(newValue, forKey: WidgetSnapshotStore.liveActivitiesEnabledKey)
        actionToast.show(newValue ? "Live Activities enabled" : "Live Activities disabled")
        #if os(iOS)
        if newValue {
            refreshLiveActivity()
        } else {
            Task { await StatusSurfaceManager.shared.syncWith(snapshots: []) }
        }
        #endif
    }


    private var acknowledgementsSection: some View {
        Section("About", symbol: "info.circle.fill", tint: .gray) {
            #if DEBUG
            SettingsDestinationLink {
                SimulatedMeshView()
            } label: {
                SettingsRowLabel("Simulated Mesh", symbol: "testtube.2", tint: .indigo)
            }
            #endif
            SettingsDestinationLink {
                UserGuideView()
            } label: {
                SettingsRowLabel("User Guide", symbol: "book.fill", tint: .orange)
            }
            // Before this there was no in-app way to report anything at
            // all — the only channel was TestFlight's own screenshot →
            // "Share Beta Feedback" gesture (which nothing pointed testers
            // to) and crash reports, which only arrive if the tester has
            // "Share With App Developers" on. Confirmed live: it was off
            // on the user's own phone, so none of their crashes ever
            // reached App Store Connect.
            Button("Report a Problem", systemImage: "ladybug") { reportProblem() }
            Text("Opens a pre-filled email with your app and node versions, with the current diagnostics log attached.")
                .font(.caption).foregroundStyle(.secondary)
            Text(Self.acknowledgementText)
                .font(.caption)
                .foregroundStyle(.secondary)
            SettingsDestinationLink {
                OpenSourceLicensesView()
            } label: {
                SettingsRowLabel("Open Source Licenses", symbol: "doc.text.fill", tint: .gray)
            }
            Text("SwiftMesh follows Dynamic Type and VoiceOver labelling throughout; no separate accessibility mode is needed.")
                .font(.caption).foregroundStyle(.secondary)
            Link("MeshCore One on GitHub", destination: Self.meshCoreOneURL)
        }
    }

    private var colorSchemeBinding: Binding<AppColorScheme> {
        Binding(
            get: { AppColorScheme(rawValue: colorSchemeRaw) ?? .system },
            set: { colorSchemeRaw = $0.rawValue }
        )
    }

    // Grouping rationale: everyday preferences first, then the data tools,
    // then outside integrations, with app security and About last. Each
    // group is one segment of the control pinned above the list.
    @ViewBuilder
    private var selectedGroupSections: some View {
        groupSections(group)
    }

    @ViewBuilder
    private func groupSections(_ group: SettingsGroup) -> some View {
        switch group {
        case .general:
            appearanceSection
            notificationsSection
            chatsSection
            mecpSection
            mapSection
            #if os(iOS)
            statusSurfaceSection
            #endif
        case .data:
            logRetentionSection
            backupSection
            rosterTransferSection
        case .integrations:
            meshAnalysisSection
            mqttSection
            meshCoreBrokerSection
            takGatewaySection
            #if os(macOS)
            localAPISection
            #endif
        case .securityAndAbout:
            securitySection
            acknowledgementsSection
        }
    }

    /// Matching settings; tapping one opens its group with the search cleared.
    @ViewBuilder
    private var searchResults: some View {
        let matches = SettingsSearchEntry.matches(searchText)
        if matches.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else {
            ForEach(matches) { entry in
                Button {
                    group = entry.group
                    searchText = ""
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                        (Text(entry.group.title) + Text(verbatim: " › ") + Text(entry.section))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var groupPicker: some View {
        Picker("Section", selection: $group) {
            ForEach(SettingsGroup.allCases) { group in
                Text(group.title).tag(group)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var appearanceSection: some View {
        Section("Appearance", symbol: "paintbrush.fill", tint: .indigo) {
            Picker("Theme", selection: colorSchemeBinding) {
                ForEach(AppColorScheme.allCases, id: \.rawValue) { scheme in
                    Text(scheme.label).tag(scheme)
                }
            }
            Picker("Accent Color", selection: $accentColorName) {
                ForEach(AppAccent.allCases) { option in
                    Label { Text(option.title) } icon: { Image(systemName: "circle.fill") }
                        .tint(option.color)
                        .tag(option.id)
                }
            }
            SettingsDestinationLink { TabOrderSettingsView() } label: { SettingsRowLabel("Tab Order", symbol: "arrow.up.arrow.down", tint: .blue) }
            SettingsDestinationLink { NodeColorsView() } label: { SettingsRowLabel("Node Colors", symbol: "paintpalette.fill", tint: .orange) }
            SettingsDestinationLink { DashboardBackgroundSettingsView() } label: { SettingsRowLabel("Dashboard Background", symbol: "photo.fill", tint: .teal) }
        }
    }

    private var notificationsSection: some View {
        Section("Notifications & Feedback", symbol: "bell.badge.fill", tint: .red) {
            Toggle("Message Notifications", isOn: $notificationsEnabled)
            Text("Per-channel and per-contact muting is still available from Chats even when this is on.")
                .font(.caption).foregroundStyle(.secondary)
            SettingsDestinationLink { MessageAutomationsView() } label: { SettingsRowLabel("Message Automations", symbol: "bolt.badge.clock.fill", tint: .orange) }
            Toggle("Haptics & Sounds", isOn: $hapticsEnabled)
            Picker("Max reconnect interval", selection: $maxReconnectIntervalSeconds) {
                Text("1 minute").tag(60)
                Text("2 minutes").tag(120)
                Text("5 minutes").tag(300)
                Text("10 minutes").tag(600)
                Text("30 minutes").tag(1800)
            }
            Text("When disconnected, SwiftMesh retries with exponential backoff up to this interval, then keeps checking at that rate. Messages received while disconnected are batched into a single notification on reconnect.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var chatsSection: some View {
        Section("Chats", symbol: "bubble.left.and.bubble.right.fill", tint: .green) {
            Toggle("Load Link Previews in Received Messages", isOn: $loadsReceivedLinkPreviews)
            Text("Off by default. When on, SwiftMesh fetches links that other people post so it can show a title and image. The site sees your IP address and when you were online, and anyone on a public channel can post a link to find that out. Previews for links you send are always shown. Only public HTTPS sites are ever fetched.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Always Auto-Scroll to New Messages", isOn: $alwaysAutoScrollToLatest)
            Text("When on, a new message always scrolls the conversation to show it, even if you've scrolled up to read earlier history. Off by default — scrolled-up conversations instead show a jump-to-latest arrow, so reading old messages isn't interrupted.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Show Path Under Messages", isOn: $showPathUnderMessages)
            Text("Shows the decoded hop path beneath each message when one is known — the real path this specific message took when available, or the currently-known path to that contact otherwise. Off by default since most messages are only a hop or two and the extra line adds up on a busy channel.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Observed repeater ID", selection: $observedRepeaterIDByteCount) {
                Text("1 byte").tag(1)
                Text("2 bytes").tag(2)
                Text("3 bytes").tag(3)
                Text("4 bytes").tag(4)
            }
            Text("Shows known repeater IDs beside echoed channel messages. Four-byte IDs are available for clearer identification when the repeater is already known locally.")
                .font(.caption).foregroundStyle(.secondary)
            SettingsDestinationLink { ChannelSenderFiltersView() } label: { SettingsRowLabel("Channel Sender Rules", symbol: "person.fill.questionmark", tint: .indigo) }
            SettingsDestinationLink { KeywordFiltersView() } label: { SettingsRowLabel("Keyword Filters", symbol: "line.3.horizontal.decrease", tint: .purple) }
            SettingsDestinationLink { LinkSafetyView() } label: { SettingsRowLabel("Link Safety", symbol: "link", tint: .red) }
        }
        Section {
            Toggle("Location", isOn: $quickReplyIncludeLocation)
            TextField("Location label (optional)", text: $quickReplyLocationLabel)
                .disabled(!quickReplyIncludeLocation)
            Toggle("Signal (SNR and RSSI)", isOn: $quickReplyIncludeSignal)
            Toggle("Hop Count", isOn: $quickReplyIncludeHops)
            Toggle("Time Received", isOn: $quickReplyIncludeTime)
        } header: {
            Text("Quick Reply")
        } footer: {
            Text("Long-press a received message and choose Quick Reply to draft an answer with these details. Leave the label empty to use your node's own location.")
        }
    }

    private var mapSection: some View {
        Section("Map", symbol: "map.fill", tint: .green) {
            Toggle("Reopen Offline Map Automatically", isOn: $mapPrefersOfflineOnLaunch)
            Text("When on, the Map tab reopens the last offline map pack you selected (Map Options > Offline Maps) every time you return to it. Turn this off to always start on the live, online map — you can still switch to an offline pack manually from Map Options.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var mecpSection: some View {
        Section("MECP (Emergency Reports)", symbol: "light.beacon.max.fill", tint: .red) {
            Toggle("Show MECP Button in Chat", isOn: $showMECPButtonInChat)
            Text("Adds a siren button to the composer for sending a structured MECP emergency report (MECP/<severity>/<codes>, per mecp.radio) as plain mesh text, with no firmware or protocol change needed. Off by default. Incoming reports are always recognized and tracked on the Incident tab regardless of this setting; MAYDAY and URGENT reports always alert, bypassing conversation mute.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    #if os(iOS)
    private var statusSurfaceSection: some View {
        Section("Widgets & Live Status", symbol: "square.grid.2x2.fill", tint: .blue) {
            Toggle("Home Screen Widget", isOn: $isWidgetSurfaceEnabled)
            Text("Disable this if you no longer want widget snapshots written while the app backgrounds.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Live Activities", isOn: liveActivitiesBinding)
            Text(liveActivitiesSupported ? "Enable a live activity stream for connection and unread status updates." : "Live Activities are disabled or unavailable in iOS settings.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Refresh Live Activity", systemImage: "arrow.clockwise") { refreshLiveActivity() }
                .disabled(!isLiveActivitySurfaceEnabled || !liveActivitiesSupported)
            // No separate Dynamic Island toggle: iOS shows a Live Activity
            // in the Dynamic Island automatically and offers apps no way to
            // opt out of one without the other. The old toggle saved a
            // setting nothing read.
            Text(liveActivitiesSupported ? "On iPhones with a Dynamic Island, the Live Activity also appears there. Turn off Live Activities to remove both." : "Enable Live Activities in iOS settings before using this status surface.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var liveActivitiesBinding: Binding<Bool> {
        Binding(get: { isLiveActivitySurfaceEnabled }, set: { newValue in
            guard !newValue || liveActivitiesSupported else {
                actionToast.show("Live Activities are unavailable in iOS settings")
                return
            }
            isLiveActivitySurfaceEnabled = newValue
        })
    }

    #endif

    private var logRetentionSection: some View {
        Section("Storage & Log Retention", symbol: "internaldrive.fill", tint: .gray) {
            Button { showingStorage = true } label: {
                SettingsRowLabel("Manage Storage", symbol: "internaldrive", tint: .gray)
            }
            .sheet(isPresented: $showingStorage, onDismiss: {
                if exportAfterStorage {
                    exportAfterStorage = false
                    promptingForBackupPassword = true
                }
            }) {
                NavigationStack {
                    StorageManagementView {
                        exportAfterStorage = true
                        showingStorage = false
                    }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingStorage = false }
                        }
                    }
                }
                #if os(macOS)
                .frame(minWidth: 560, idealWidth: 620, minHeight: 520, idealHeight: 620)
                #endif
            }
            Picker("Max local log file size", selection: $meshLogMaxSizeMB) {
                ForEach(MeshLogStorage.allowedMaxFileSizesMB, id: \.self) { mb in
                    Text("\(mb) MB").tag(mb)
                }
            }
            .pickerStyle(.segmented)
            Text("Applies to persistent companion and repeater logs Siri can review. Increase for deeper context; lower values reduce disk use when storage is tight.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Clear Stored Logs", role: .destructive) { showingClearLogsConfirmation = true }
            Text("Removes the on-device log history. New companion-node and repeater events will continue to be recorded.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var backupSection: some View {
        Section("Data Management", symbol: "externaldrive.fill", tint: .gray) {
            Button("Export App Backup") { promptingForBackupPassword = true }
            Button("Restore App Backup", role: .destructive) { showingBackupImporter = true }
            Text("New backups require a password and include devices, contacts, channel keys, messages, reactions and preferences. Older unencrypted backups can still be restored. Keep them private. The node's own identity key, repeater admin passwords, and device firmware settings are not included.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var rosterTransferSection: some View {
        Section("Contacts & Companion Transfer", symbol: "person.2.fill", tint: .orange) {
            if hub.connections.isEmpty {
                Text("Connect a companion before exporting or importing a roster.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Picker("Companion", selection: $rosterProfileID) {
                    ForEach(hub.connections) { connection in
                        Text(connection.displayName).tag(connection.profileID)
                    }
                }
                Toggle("Include Private Channel Keys", isOn: $rosterIncludesPrivateChannelKeys)
                    .onChange(of: rosterIncludesPrivateChannelKeys) { _, _ in removeRosterShareFile() }
                if rosterIncludesPrivateChannelKeys {
                    Text("Anyone who gets this file can read and post on \(RosterTransferService.privateChannelCount(for: rosterProfileID, context: modelContext)) private channel(s). Only share it with people who should be in all of them.")
                        .font(.caption2)
                        .foregroundStyle(Color.accessibleError)
                }
                Button("Export Roster") { exportRoster() }
                Button("Prepare Nearby Share") { prepareRosterShare() }
                if let rosterShareURL {
                    ShareLink(item: rosterShareURL, preview: SharePreview("SwiftMesh Roster")) {
                        Label("Share Roster", systemImage: "square.and.arrow.up")
                    }
                }
                Button("Import Roster") { showingRosterImporter = true }
            }
            Text("A roster carries contacts (names, keys, paths, last positions) and hashtag channels. It never includes messages, logs, passwords, your node's private key, permission grants such as Remote CLI, your block list, or notes. Private channel keys are left out unless you turn them on above. Importing only adds contacts and channels you don't already have; it never changes existing ones.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onDisappear { removeRosterShareFile() }
        .alert("Import Roster?", isPresented: Binding(
            get: { pendingRosterImportData != nil },
            set: { if !$0 { pendingRosterImportData = nil } }
        )) {
            Button("Cancel", role: .cancel) { pendingRosterImportData = nil }
            Button("Import") { confirmRosterImport() }
        } message: {
            Text(pendingRosterImportSummary)
        }
    }

    private var meshAnalysisSection: some View {
        Section("Mesh Analysis", symbol: "sparkles", tint: .purple) {
            Toggle("Enable Siri and on-device analysis", isOn: $siriAnalysisEnabled)
            Text("When enabled, Siri can run the Analyze Mesh Health action and SwiftMesh can use Apple Intelligence to summarize retained logs. Log collection remains local either way.")
                .font(.caption).foregroundStyle(.secondary)
            Button(isAnalyzingMeshLogs ? "Analyzing Local Logs..." : "Analyze Mesh Health") {
                Task {
                    isAnalyzingMeshLogs = true
                    meshAnalysis = await MeshLogAnalysisService.shared.analyze()
                    isAnalyzingMeshLogs = false
                }
            }
            .disabled(isAnalyzingMeshLogs || !siriAnalysisEnabled)
            SettingsDestinationLink("Mesh Analyzer Chat") {
                MeshAnalyzerChatView()
            }
            .disabled(!siriAnalysisEnabled)
            if let meshAnalysis {
                Text(meshAnalysis.report).font(.caption)
                Text(meshAnalysis.modelStatus).font(.caption2).foregroundStyle(.secondary)
            } else {
                Text("Uses retained companion-node and repeater logs. Apple Intelligence summarizes the local evidence when it is available; no mesh logs are sent to a third-party service.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var securitySection: some View {
        Section("App Security", symbol: "lock.shield.fill", tint: .green) {
            Toggle("App Lock (Face ID / Touch ID)", isOn: Bindable(hub.appLock).isEnabled)
            // Same underlying switch as "Enable Siri and on-device analysis"
            // in Mesh Analysis (siriAnalysisEnabledKey) — mirrored here,
            // inverted and framed around privacy, so it's discoverable by
            // someone scanning Settings for an AI kill switch rather than
            // someone looking for Siri integration.
            Toggle("Disable All AI Features", isOn: Binding(
                get: { !siriAnalysisEnabled },
                set: { siriAnalysisEnabled = !$0 }
            ))
            Text("Turns off Siri mesh analysis, Mesh Analyzer, and Catch Me Up together — the same switch as \"Enable Siri and on-device analysis\" in Mesh Analysis, just inverted here for visibility.")
                .font(.caption).foregroundStyle(.secondary)
            SettingsDestinationLink { SavedRepeaterPasswordsView() } label: { SettingsRowLabel("Saved Repeater & Room Passwords", symbol: "key.fill", tint: .gray) }
        }
    }

    private var mqttSection: some View {
        Section("MQTT (Home Assistant)", symbol: "house.fill", tint: .teal) {
            Toggle("Publish Status to MQTT", isOn: $mqttEnabled)
                // The Save button below only exists while `mqttEnabled` is
                // true — flipping this off makes it vanish in the same
                // instant, before it could ever be tapped, so a manual
                // Save can never actually apply "disabled." Apply the
                // on/off state immediately instead; Save still handles the
                // rest of the fields for whenever it's enabled.
                .onChange(of: mqttEnabled) { _, _ in saveMQTTSettings() }
            if mqttEnabled {
                TextField("Broker Host", text: $mqttHost)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                TextField("Port", text: $mqttPort)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    .focused($mqttPortFieldFocused)
                    .toolbar {
                        // .numberPad has no Return key — without this,
                        // there is no way to dismiss it at all.
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button("Done") { mqttPortFieldFocused = false }
                        }
                    }
                    #endif
                Toggle("Use TLS", isOn: $mqttUseTLS)
                TextField("Username (optional)", text: $mqttUsername)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                SecureField("Password (optional)", text: $mqttPassword)
                TextField("Topic Prefix", text: $mqttTopicPrefix)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                Toggle("Home Assistant Discovery", isOn: $mqttHomeAssistantDiscovery)

                Toggle("Strict WebSocket Frames (binary only)", isOn: $strictWebSocketFrames)
                Text("On the next connection, reject text frames from the broker. Enable only for brokers that send binary frames.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Button("Save MQTT Settings", action: saveMQTTSettings)
                if let lastError = MQTTBridgeService.shared?.lastError {
                    Text(lastError).font(.caption).foregroundStyle(Color.accessibleError)
                } else if MQTTBridgeService.shared?.isConnected == true {
                    Text("Connected").font(.caption).foregroundStyle(Color.accessibleSuccess)
                }
            }
            Text("Publishes each saved device's online/offline status, battery, and unread count every 30 seconds while connected. This is one-way: SwiftMesh never subscribes to inbound MQTT topics, so nothing on the broker can send a mesh message or change a setting.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// This device's own 32-byte MeshCore public key, hex-encoded, from
    /// whichever connected radio has reported self info — the identity the
    /// device-signing username (`v1_<hex>`) is derived from. `nil` until a
    /// radio has actually connected and sent its self info.
    private var ownPublicKeyHex: String? {
        let connected = hub.connections.filter { $0.state == .connected }
        let source = connected.first ?? hub.connections.first
        return source?.selfInfo?.publicKey.hexString
    }

    /// The radio whose identity the broker login uses, and a way to have it
    /// sign. The signer is nil unless that radio is connected right now.
    private var brokerSigningSource: (publicKey: Data?, sign: MeshCoreBrokerService.Signer?) {
        let connected = hub.connections.filter { $0.state == .connected }
        guard let source = connected.first ?? hub.connections.first else { return (nil, nil) }
        guard source.state == .connected, let nodeConfig = hub.services(for: source)?.nodeConfig else {
            return (source.selfInfo?.publicKey, nil)
        }
        return (source.selfInfo?.publicKey, { @MainActor data in await nodeConfig.sign(data) })
    }

    private var meshCoreBrokerSection: some View {
        Section("MeshCore MQTT Network", symbol: "network", tint: .blue) {
            DisclosureGroup("Public Broker Credentials") {
                Picker("Broker", selection: $meshCoreBrokerPreset) {
                    ForEach(MeshCoreBrokerPreset.allCases) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                if let website = meshCoreBrokerPreset.websiteURL {
                    Link(destination: website) {
                        Label("\(meshCoreBrokerPreset.label) Website", systemImage: "safari")
                    }
                    Text("There's no account to create: your node's key is the login. The operator's site has its map, region codes and any account linking.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if let presetHost = meshCoreBrokerPreset.connection.host {
                    LabeledContent("Host", value: "\(presetHost):\(meshCoreBrokerPreset.connection.port)")
                } else {
                    TextField("Broker Host", text: $meshCoreBrokerCustomHost)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    if meshCoreBrokerPreset != .custom {
                        Text("SwiftMesh doesn't have a confirmed hostname for this broker. Enter the one from your operator's documentation.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if meshCoreBrokerPreset == .custom {
                    TextField("Port", text: $meshCoreBrokerCustomPort)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    TextField("WebSocket Path (e.g. /ws or /mqtt)", text: $meshCoreBrokerCustomWSPath)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                } else {
                    LabeledContent("WebSocket Path", value: meshCoreBrokerPreset.connection.wsPath)
                }
                if let ownPublicKeyHex {
                    LabeledContent("Username", value: MeshCoreBrokerPreset.deviceSigningUsername(publicKeyHex: ownPublicKeyHex))
                        .font(.caption)
                } else {
                    Text("Connect a MeshCore radio at least once to derive the device-signing username from its public key. Testing needs it.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Toggle("Sign With Node", isOn: $meshCoreBrokerSignsWithNode)
                if !meshCoreBrokerSignsWithNode {
                    SecureField("Device-Signing Token (pasted)", text: $meshCoreBrokerToken)
                }
                HStack {
                    Button("Save", action: saveMeshCoreBrokerSettings)
                    Button("Test Connection") { testMeshCoreBrokerConnection() }
                        .disabled(meshCoreBrokerIsTesting || ownPublicKeyHex == nil)
                    if meshCoreBrokerIsTesting {
                        ProgressView().controlSize(.small)
                    }
                }
                // Without a style, a tap anywhere in this Form row ran both
                // buttons: Save also tested the connection.
                .buttonStyle(.borderless)
                if let meshCoreBrokerTestError {
                    Text(meshCoreBrokerTestError).font(.caption).foregroundStyle(Color.accessibleError)
                } else if meshCoreBrokerTestSucceeded {
                    Text("Broker accepted this token").font(.caption).foregroundStyle(Color.accessibleSuccess)
                }
            }
            meshCoreUplinkControls
            Text("Connects to a public MeshCore MQTT network (LetsMesh and similar operators) over MQTT-over-WebSocket. With Sign With Node on, the connected radio signs a fresh login token with its own key each time; the key never leaves the radio. Turn it off to paste a token from other tooling instead. \"Test Connection\" only checks whether the broker accepts the token and publishes nothing.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Packet-logger uplink: off by default, applied as soon as it's toggled
    /// so switching it off stops sharing immediately.
    @ViewBuilder
    private var meshCoreUplinkControls: some View {
        Toggle("Share Heard Packets", isOn: $meshCoreUplinkEnabled)
            .onChange(of: meshCoreUplinkEnabled) { _, _ in saveMeshCoreUplinkSettings() }
        if meshCoreUplinkEnabled {
            TextField("Region (IATA code, e.g. DEN)", text: $meshCoreUplinkIATA)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.characters)
                #endif
                .onSubmit { saveMeshCoreUplinkSettings() }
            if !MeshCoreBrokerSettingsStore.isValidIATA(normalizedIATA(meshCoreUplinkIATA)) {
                Text("Enter the 3-letter airport code for your area, or \"test\".")
                    .font(.caption2).foregroundStyle(Color.accessibleError)
            }
            if let uplink = MeshCoreUplinkService.shared {
                if let error = uplink.lastError {
                    Text(error).font(.caption).foregroundStyle(Color.accessibleError)
                } else if uplink.isConnected {
                    Text("Sharing: \(uplink.packetsSent) packets sent this session")
                        .font(.caption).foregroundStyle(Color.accessibleSuccess)
                } else {
                    Text("Waiting for a connected radio").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        Text("Off by default. When on, every packet your radio hears (with its signal strength and route) is sent to the broker above as an observer, for its coverage maps and analyzer. Most packets are encrypted, but public channel messages and adverts can be read by anyone with the data. Runs only while SwiftMesh is running with a radio connected. Nothing from the broker is sent into the mesh.")
            .font(.caption2).foregroundStyle(.secondary)
    }

    private func normalizedIATA(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        return trimmed.lowercased() == "test" ? "test" : trimmed.uppercased()
    }

    private func saveMeshCoreUplinkSettings() {
        saveMeshCoreBrokerSettings()
        MeshCoreBrokerSettingsStore.iataCode = normalizedIATA(meshCoreUplinkIATA)
        meshCoreUplinkIATA = MeshCoreBrokerSettingsStore.iataCode
        MeshCoreBrokerSettingsStore.uplinkEnabled = meshCoreUplinkEnabled
        MeshCoreUplinkService.shared?.applySettingsChanged()
    }

    private var takGatewaySection: some View {
        Section("TAK Gateway", symbol: "scope", tint: .orange) {
            Toggle("Relay to ATAK / WinTAK", isOn: $takGatewayEnabled)
                .onChange(of: takGatewayEnabled) { _, _ in saveTAKGatewaySettings() }
            if takGatewayEnabled {
                TextField("Callsign", text: $takGatewayOwnCallsign)
                    .autocorrectionDisabled()
                Toggle("Relay Contact Positions", isOn: $takGatewayRelayPositions)
                    // Applied immediately, not on Save: turning off a
                    // location broadcast and leaving Settings must stop it.
                    .onChange(of: takGatewayRelayPositions) { _, newValue in
                        TAKGatewaySettingsStore.relayPositions = newValue
                        TAKGatewayService.shared?.applySettingsChanged()
                    }
                Text("Off by default. This broadcasts this device's position and every unblocked mesh contact heard in the last 24 hours as CoT markers, every 30 seconds. That's a bigger exposure decision than relaying an emergency report someone explicitly sent. MECP MAYDAY/URGENT alerts relay regardless of this setting.")
                    .font(.caption2).foregroundStyle(.secondary)
                Toggle("UDP Broadcast / Multicast", isOn: $takGatewayUDPEnabled)
                if takGatewayUDPEnabled {
                    TextField("Host", text: $takGatewayUDPHost)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                    TextField("Port", text: $takGatewayUDPPort)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    Text("Defaults to ATAK's own SA Multicast group (239.2.3.1:6969), which any ATAK on the same local network picks up with no server setup.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Toggle("TAK Server", isOn: $takGatewayServerEnabled)
                if takGatewayServerEnabled {
                    TextField("TAK Server Host", text: $takGatewayServerHost)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                    TextField("Port", text: $takGatewayServerPort)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    Toggle("Use TLS", isOn: $takGatewayServerUseTLS)
                    Text("Plain TCP, or server-authenticated TLS only. TAK Server's usual mutual-TLS client-certificate federation auth isn't supported; a server that requires a client cert will reject this.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Button("Save TAK Gateway Settings", action: saveTAKGatewaySettings)
                if let lastError = TAKGatewayService.shared?.lastError {
                    Text(lastError).font(.caption).foregroundStyle(Color.accessibleError)
                }
            }
            Text("Relays real (non-drill) MAYDAY/URGENT MECP reports to TAK as CoT 911 alerts, and optionally this device's and its mesh contacts' positions as CoT markers. Built against the public CoT/TAK event schema, not mesh-client's code. This project has no physical ATAK/WinTAK install to verify rendering against, so treat it as best-effort until you've checked it against your own TAK setup.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    #if os(macOS)
    private var localAPISection: some View {
        Section("Local API", symbol: "terminal.fill", tint: .gray) {
            Toggle("Enable Local API", isOn: $localAPIEnabled)
                // Same fix as MQTT's toggle above — the Save button only
                // exists while enabled, so it could never be reached to
                // actually apply "disabled."
                .onChange(of: localAPIEnabled) { _, _ in saveLocalAPISettings() }
            if localAPIEnabled {
                TextField("Port", text: $localAPIPort)
                Toggle("Share Telemetry Metrics", isOn: $shareTelemetryMetrics)
                Text("Authorized API clients can request a radio’s 24-hour sample count and latest sample age. No sensor values or node identifiers are included.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Allow access from other devices on the network", isOn: $localAPIAllowLAN)
                    .onChange(of: localAPIAllowLAN) { _, _ in saveLocalAPISettings() }
                LabeledContent("Bearer Token") {
                    Text(localAPIToken)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
                Button("Regenerate Token") {
                    localAPIToken = LocalAPISettingsStore.regenerateToken()
                    saveLocalAPISettings()
                }
                Button("Save Local API Settings", action: saveLocalAPISettings)
                if let lastError = LocalAPIServer.shared?.lastError {
                    Text(lastError).font(.caption).foregroundStyle(Color.accessibleError)
                } else if LocalAPIServer.shared?.isRunning == true {
                    // String(_:) so the port isn't number-formatted ("8,787").
                    let port = String(LocalAPISettingsStore.port)
                    Text("Listening on port \(port)").font(.caption).foregroundStyle(Color.accessibleSuccess)
                    if let url = URL(string: "http://localhost:\(port)/") {
                        LabeledContent("Address") {
                            Link(url.absoluteString, destination: url)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            Text("A local HTTP API for scripts and automation tools: GET /status, GET /contacts?device=<id>, POST /message. Every request needs \"Authorization: Bearer <token>\" above. By default only this Mac can reach it (localhost). Turning on network access exposes it to every device on your network over plain HTTP — the token is the only protection, so keep it private and only do that on a trusted network.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func saveLocalAPISettings() {
        LocalAPISettingsStore.isEnabled = localAPIEnabled
        // Clamp to a real TCP port; the store also refuses to persist
        // anything outside 1…65535 (0 used to mean "ephemeral port").
        let requestedPort = Int(localAPIPort) ?? 8787
        LocalAPISettingsStore.port = (1...65535).contains(requestedPort) ? requestedPort : 8787
        localAPIPort = String(LocalAPISettingsStore.port)
        LocalAPISettingsStore.allowLANAccess = localAPIAllowLAN
        LocalAPIServer.shared?.applySettingsChanged()
        actionToast.show(localAPIEnabled ? "Local API enabled" : "Local API disabled")
    }
    #endif

    private func saveMQTTSettings() {
        MQTTSettingsStore.isEnabled = mqttEnabled
        MQTTSettingsStore.host = mqttHost.trimmingCharacters(in: .whitespaces)
        let requestedMQTTPort = Int(mqttPort) ?? 1883
        MQTTSettingsStore.port = (1...65535).contains(requestedMQTTPort) ? requestedMQTTPort : 1883
        mqttPort = String(MQTTSettingsStore.port)
        MQTTSettingsStore.useTLS = mqttUseTLS
        MQTTSettingsStore.username = mqttUsername
        MQTTSettingsStore.password = mqttPassword
        MQTTSettingsStore.topicPrefix = mqttTopicPrefix.trimmingCharacters(in: .whitespaces)
        MQTTSettingsStore.homeAssistantDiscovery = mqttHomeAssistantDiscovery
        MQTTBridgeService.shared?.applySettingsChanged()
        // Note: strict WS frames is read at connect-time from UserDefaults ("mqttStrictWSFrames").
        actionToast.show(mqttEnabled ? "MQTT settings saved — connecting…" : "MQTT publishing disabled")
    }

    private func saveMeshCoreBrokerSettings() {
        MeshCoreBrokerSettingsStore.preset = meshCoreBrokerPreset
        MeshCoreBrokerSettingsStore.customHost = meshCoreBrokerCustomHost.trimmingCharacters(in: .whitespaces)
        let requestedPort = Int(meshCoreBrokerCustomPort) ?? 443
        MeshCoreBrokerSettingsStore.customPort = (1...65535).contains(requestedPort) ? requestedPort : 443
        meshCoreBrokerCustomPort = String(MeshCoreBrokerSettingsStore.customPort)
        MeshCoreBrokerSettingsStore.customWSPath = meshCoreBrokerCustomWSPath.trimmingCharacters(in: .whitespaces)
        MeshCoreBrokerSettingsStore.deviceSigningToken = meshCoreBrokerToken
        MeshCoreBrokerSettingsStore.signsTokenWithNode = meshCoreBrokerSignsWithNode
        MeshCoreBrokerSettingsStore.iataCode = normalizedIATA(meshCoreUplinkIATA)
        MeshCoreUplinkService.shared?.applySettingsChanged()
        actionToast.show("MeshCore broker settings saved")
    }

    private func saveTAKGatewaySettings() {
        guard takGatewayEnabled else {
            TAKGatewaySettingsStore.isEnabled = false
            TAKGatewayService.shared?.applySettingsChanged()
            actionToast.show("TAK Gateway disabled")
            return
        }
        let udp = takGatewayUDPHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let server = takGatewayServerHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (udp.isEmpty || TAKGatewaySettingsStore.validHost(udp)),
              (server.isEmpty ? !takGatewayServerEnabled : TAKGatewaySettingsStore.validHost(server)) else {
            takGatewayEnabled = TAKGatewaySettingsStore.isEnabled
            actionToast.show("Enter a host name or IP address without a URL or credentials.")
            return
        }
        TAKGatewaySettingsStore.isEnabled = takGatewayEnabled
        TAKGatewaySettingsStore.ownCallsign = takGatewayOwnCallsign.trimmingCharacters(in: .whitespaces)
        TAKGatewaySettingsStore.relayPositions = takGatewayRelayPositions
        TAKGatewaySettingsStore.udpEnabled = takGatewayUDPEnabled
        TAKGatewaySettingsStore.udpHost = udp
        let requestedUDPPort = Int(takGatewayUDPPort) ?? 6969
        TAKGatewaySettingsStore.udpPort = (1...65535).contains(requestedUDPPort) ? requestedUDPPort : 6969
        takGatewayUDPPort = String(TAKGatewaySettingsStore.udpPort)
        TAKGatewaySettingsStore.takServerEnabled = takGatewayServerEnabled
        TAKGatewaySettingsStore.takServerHost = server
        let requestedServerPort = Int(takGatewayServerPort) ?? 8087
        TAKGatewaySettingsStore.takServerPort = (1...65535).contains(requestedServerPort) ? requestedServerPort : 8087
        takGatewayServerPort = String(TAKGatewaySettingsStore.takServerPort)
        TAKGatewaySettingsStore.takServerUseTLS = takGatewayServerUseTLS
        TAKGatewayService.shared?.applySettingsChanged()
        actionToast.show("TAK Gateway settings saved")
    }

    private func testMeshCoreBrokerConnection() {
        saveMeshCoreBrokerSettings()
        let signer = brokerSigningSource
        meshCoreBrokerIsTesting = true
        meshCoreBrokerTestError = nil
        meshCoreBrokerTestSucceeded = false
        Task {
            do {
                try await MeshCoreBrokerService.testConnection(publicKey: signer.publicKey, sign: signer.sign)
                meshCoreBrokerTestSucceeded = true
            } catch let error as MeshCoreBrokerService.TestError {
                meshCoreBrokerTestError = error.localizedDescription
            } catch {
                meshCoreBrokerTestError = error.userSentence
            }
            meshCoreBrokerIsTesting = false
        }
    }

    #if os(iOS)
    private func refreshLiveActivity() {
        hub.refreshWidgetSnapshots(modelContext: modelContext)
        actionToast.show("Live Activity requested")
    }
    #endif

    private func reportProblem() {
        let report = ProblemReport.make(hub: hub)
        #if os(iOS)
        if MFMailComposeViewController.canSendMail() {
            pendingProblemReport = report
            return
        }
        #elseif os(macOS)
        if report.composeWithSharingService() {
            return
        }
        #endif
        // No mail client that can take the attachment: fall back to a plain
        // mailto: link (routes to whatever default mail app is set, no
        // attachment), and if even that can't open, at least hand over the
        // address rather than failing silently.
        guard let url = report.mailtoURL else {
            report.copyRecipientToPasteboard()
            actionToast.show("Address copied: \(ProblemReport.recipient)")
            return
        }
        openURL(url) { accepted in
            guard !accepted else { return }
            report.copyRecipientToPasteboard()
            actionToast.show("No mail app found — address copied: \(ProblemReport.recipient)")
        }
    }
}

/// Everything a bug report email needs, gathered up front so the three
/// delivery paths (MessageUI sheet on iOS, NSSharingService on macOS, and
/// the attachment-less mailto: fallback on both) all send identical
/// context. The diagnostics log is the same text the Diagnostics tab's
/// Export button produces, so a report attaches exactly what the developer
/// would otherwise have to ask the tester to go find and send separately.
private struct ProblemReport: Identifiable {
    static let recipient = "support@bubbleheaddesigns.com"
    static let attachmentName = "SwiftMesh-Diagnostics.txt"

    let id = UUID()
    let subject: String
    let details: String
    let attachment: Data?

    @MainActor
    static func make(hub: DeviceHub) -> ProblemReport {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        #if os(iOS)
        let platform = "iOS"
        #else
        let platform = "macOS"
        #endif
        var lines = ["SwiftMesh \(version) (\(build)) · \(platform) \(ProcessInfo.processInfo.operatingSystemVersionString) · \(hardwareModel)"]

        let connected = hub.connections.filter { $0.state == .connected }
        if connected.isEmpty {
            lines.append("Node: none connected")
        } else {
            for connection in connected {
                let firmware = connection.deviceInfo.map { "\($0.model), firmware \($0.version) (\($0.firmwareBuild))" }
                    ?? "firmware not yet reported"
                lines.append("Node: \(connection.displayName) — \(firmware), via \(transportLabel(connection.kind))")
            }
        }

        // Prefer the connected node's log; fall back to any saved device's
        // so a report about a connection that just dropped still carries
        // the events leading up to it.
        let source = connected.first ?? hub.connections.first
        let attachment = source.flatMap { hub.services(for: $0)?.diagnostics.exportLogText().data(using: .utf8) }

        return ProblemReport(
            subject: "SwiftMesh problem report — \(version) (\(build))",
            details: lines.joined(separator: "\n"),
            attachment: attachment
        )
    }

    func body(logAttached: Bool) -> String {
        """
        What happened:


        What you expected:


        Steps to reproduce:
        1.
        2.

        --- Please keep the details below ---
        \(details)
        Diagnostics log: \(logAttached ? "attached (\(Self.attachmentName))" : "not attached — export it from Diagnostics if it's relevant")
        """
    }

    var mailtoURL: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = Self.recipient
        components.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: body(logAttached: false)),
        ]
        return components.url
    }

    func copyRecipientToPasteboard() {
        #if os(iOS)
        UIPasteboard.general.string = Self.recipient
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.recipient, forType: .string)
        #endif
    }

    #if os(macOS)
    /// Opens the default mail client with the log attached. Returns false
    /// when no client is available so the caller can fall back to mailto:.
    func composeWithSharingService() -> Bool {
        guard let service = NSSharingService(named: .composeEmail) else { return false }
        service.recipients = [Self.recipient]
        service.subject = subject
        var attachmentURL: URL?
        if let attachment {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(Self.attachmentName)
            if (try? attachment.write(to: url, options: .atomic)) != nil {
                attachmentURL = url
            }
        }
        var items: [Any] = [body(logAttached: attachmentURL != nil)]
        if let attachmentURL { items.append(attachmentURL) }
        guard service.canPerform(withItems: items) else { return false }
        service.perform(withItems: items)
        return true
    }
    #endif

    private static var hardwareModel: String {
        #if os(macOS)
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "Mac" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "Mac" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #else
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        #endif
    }

    private static func transportLabel(_ kind: TransportKind) -> String {
        switch kind {
        case .bluetooth: "Bluetooth"
        case .wifi: "Wi-Fi"
        #if os(macOS)
        case .serial: "USB serial"
        #endif
        }
    }
}

#if os(iOS)
private struct MailComposeView: UIViewControllerRepresentable {
    let report: ProblemReport
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let controller = MFMailComposeViewController()
        controller.mailComposeDelegate = context.coordinator
        controller.setToRecipients([ProblemReport.recipient])
        controller.setSubject(report.subject)
        controller.setMessageBody(report.body(logAttached: report.attachment != nil), isHTML: false)
        if let attachment = report.attachment {
            controller.addAttachmentData(attachment, mimeType: "text/plain", fileName: ProblemReport.attachmentName)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: MFMailComposeViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }

    // @preconcurrency: MessageUI's delegate protocol isn't main-actor
    // annotated, but UIKit always calls it on the main thread — this lets
    // a @MainActor coordinator satisfy it without a nonisolated hop.
    @MainActor
    final class Coordinator: NSObject, @preconcurrency MFMailComposeViewControllerDelegate {
        private let dismiss: DismissAction

        init(dismiss: DismissAction) {
            self.dismiss = dismiss
        }

        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            dismiss()
        }
    }
}
#endif
