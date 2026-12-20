//
//  RootView.swift
//  SwiftMesh
//

import SwiftUI
import SwiftData
import Observation
import MeshCore

@MainActor
@Observable
final class ActionToastCenter {
    /// Single shared instance, accessed directly rather than through the
    /// SwiftUI environment. Environment lookup fatal-errored when a view
    /// was evaluated in a detached hosting context (seen live on macOS:
    /// "No Observable object of type ActionToastCenter found"). Observation
    /// tracks plain property reads in body, so toast rendering still
    /// invalidates correctly without the environment plumbing.
    static let shared = ActionToastCenter()

    private(set) var message: String?
    private var dismissTask: Task<Void, Never>?

    func show(_ message: String) {
        self.message = message
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        message = nil
    }
}

struct RootView: View {
    @Environment(DeviceHub.self) private var hub
    private let actionToast = ActionToastCenter.shared
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var selection: DeviceConnection.ID?
    @State private var selectedTab: WorkspaceTab = .chats
    @State private var showingScanner = false
    @State private var showingWiFiConnection = false
    @State private var pendingRemoval: DeviceConnection?
    @State private var showingOnboarding = !UserDefaults.standard.bool(forKey: "didCompleteOnboarding")
    @State private var isUnlocking = false
    @State private var showingSettings = false
    /// Small, cross-device dataset (open MAYDAY/URGENT reports only) — not
    /// worth a dynamic per-selected-connection predicate in a view this
    /// size; filtered to the selected device below instead.
    @Query(filter: #Predicate<MECPIncident> { $0.isResolved == false && $0.severityRawValue <= 1 })
    private var openCriticalIncidents: [MECPIncident]
    @State private var pendingMeshCoreLink: URL?
    @AppStorage("colorSchemeOverride") private var colorSchemeRaw = AppColorScheme.system.rawValue
    @AppStorage(AppAccent.storageKey) private var accentColorName = AppAccent.defaultName
    /// Settings › Appearance › Tab Order, also used for the sidebar.
    @AppStorage(WorkspaceTab.orderKey) private var tabOrderRaw = ""
    /// What Chats or Contacts has open, for the three-column layout's
    /// detail column; cleared when switching device.
    @State private var detailSelection = WorkspaceDetailSelection()
    /// The whole window's safe-area insets, for WorkspaceChrome.
    @State private var windowInsets = EdgeInsets()
    @State private var windowWidth: CGFloat = 0
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    /// The person closed the sidebar on the unfolded Duo; see
    /// applyNarrowSidebarVisibility.
    @State private var sidebarDismissedByUser = false
    @State private var settingSidebarVisibility = false
    /// The person slid the sidebar out while it was hidden; the next
    /// section pick slides it away again.
    @State private var sidebarOpenedByUser = false

    private var isLocked: Bool { hub.appLock.isEnabled && !hub.appLock.isUnlocked }

    var body: some View {
        Group {
            if isLocked {
                LockedView(isUnlocking: isUnlocking) {
                    isUnlocking = true
                    Task {
                        _ = await hub.appLock.unlock()
                        isUnlocking = false
                    }
                }
            } else {
                content
            }
        }
        .task {
            if hub.appLock.isEnabled { _ = await hub.appLock.unlock() }
        }
        // Sidebar layout (iPad/macOS); DeviceWorkspaceView handles iPhone.
        .onReceive(NotificationCenter.default.publisher(for: .swiftMeshSelectWorkspaceTab)) { notification in
            if let tab = notification.object as? WorkspaceTab { selectedTab = tab }
        }
        .onReceive(NotificationCenter.default.publisher(for: .swiftMeshOpenThread)) { notification in
            guard
                let info = notification.object as? MessageNotificationInfo,
                let connection = hub.connections.first(where: { $0.profileID == info.deviceProfileID })
            else { return }
            selection = connection.id
            selectedTab = .chats
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .swiftMeshNavigateToThread, object: info)
            }
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            hub.appLock.lock()
        }
        .onReceive(NotificationCenter.default.publisher(for: .swiftMeshReadThroughEnd)) { note in
            guard let profile = note.object as? String else { return }
            hub.readThroughEnd(profileID: profile)
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { note in
            guard note.affectsStatusSnapshots else { return }
            hub.storeDidChange(modelContext: modelContext)
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background:
                hub.refreshWidgetSnapshots(modelContext: modelContext)
            case .active:
                // A Wi-Fi/serial connection has no background execution at
                // all, and even BLE's background mode can still be cut
                // short by the OS — either way, the status surfaces may be
                // showing whatever was true when the app was last
                // backgrounded rather than what's actually in the message
                // store now. Force a correct snapshot the moment the app
                // is back in front of the user, rather than waiting on the
                // next connection-state change or message event to happen
                // to fire one.
                hub.refreshWidgetSnapshots(modelContext: modelContext)
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        #endif
        #if os(macOS)
        // macOS has no didEnterBackground, so the lock used to engage only
        // at launch and never again for the life of the process. Re-lock
        // when the app is hidden, the screen locks or sleeps, or the user
        // session switches away: the moments someone else could walk up.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in
            hub.appLock.lock()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in
            hub.appLock.lock()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in
            hub.appLock.lock()
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsLocked"))) { _ in
            hub.appLock.lock()
        }
        #endif
        .sheet(isPresented: $showingOnboarding) {
            OnboardingView(isPresented: $showingOnboarding)
        }
        .removeDeviceConfirmation($pendingRemoval)
        // A meshcore:// link tapped in Messages, Safari, or shared from
        // another app now opens SwiftMesh directly (see project.yml's
        // CFBundleURLTypes) instead of requiring the link text to be
        // manually copied into Import Contact.
        .onOpenURL { url in
            guard url.scheme?.lowercased() == "meshcore" else { return }
            // `meshcore://status` is the Live Activity / Dynamic Island tap
            // target — it just means "open the app", not "import this".
            guard url.host?.lowercased() != "status" else { return }
            pendingMeshCoreLink = url
        }
        // Gated on the lock: this sheet is attached outside the LockedView
        // branch, so a meshcore:// link opened while locked used to present
        // a working channel screen right over the lock screen. The link
        // now waits (pendingMeshCoreLink stays set) until unlock.
        .sheet(isPresented: Binding(
            get: { pendingMeshCoreLink != nil && !isLocked },
            set: { if !$0 { pendingMeshCoreLink = nil } }
        )) {
            if let url = pendingMeshCoreLink {
                if let connection = selectedConnection, let services = hub.services(for: connection) {
                    MeshCoreLinkImportView(connection: connection, services: services, url: url)
                } else {
                    NavigationStack {
                        ContentUnavailableView(
                            "No Device Connected",
                            systemImage: "antenna.radiowaves.left.and.right.slash",
                            description: Text("Connect a MeshCore node first, then open this link again.")
                        )
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { pendingMeshCoreLink = nil }
                            }
                        }
                    }
                }
            }
        }
        .preferredColorScheme((AppColorScheme(rawValue: colorSchemeRaw) ?? .system).colorScheme)
        .tint(accentColor)
        .overlay(alignment: .bottom) {
            if let message = actionToast.message {
                ActionToast(message: message) {
                    actionToast.dismiss()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: actionToast.message)
    }

    private var accentColor: Color { AppAccent(name: accentColorName).color }

    private var content: some View {
        Group {
            if PlatformIdiom.wantsSidebarStyle(horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass) {
                sidebarStyleContent
            } else {
                stackStyleContent
            }
        }
        #if os(iOS)
        .environment(\.windowHasSideStatusColumn, isSideStatusColumn(windowInsets))
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { windowInsets = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .onChange(of: selectedTab) { _, _ in applyNarrowSidebarVisibility() }
        .onChange(of: isUnfoldedDuo) { _, _ in applyNarrowSidebarVisibility() }
        .onChange(of: isNarrowWideScreen) { _, _ in applyNarrowSidebarVisibility() }
        .onChange(of: columnVisibility) { old, visibility in sidebarVisibilityChanged(from: old, to: visibility) }
        .onAppear { applyNarrowSidebarVisibility() }
        #endif
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if AppModelContainer.isUsingInMemoryFallback {
                    Label("SwiftMesh couldn't open its saved data. Nothing will be kept after you quit, and new messages are being left on your radio until the next launch. Restart the app; if this keeps happening, use Settings > Report a Problem.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red)
                }
                if let selectedConnection { SyncProgressBanner(connection: selectedConnection) }
            }
        }
    }

    /// macOS / sidebar-style iPad: NavigationSplitView with device list + tab sidebar.
    private var sidebarStyleContent: some View {
        sidebarSplitView
        #if os(macOS)
        .navigationSplitViewStyle(.prominentDetail)
        .frame(minWidth: 700, idealWidth: 960, minHeight: 500, idealHeight: 680)
        #endif
        .sheet(isPresented: $showingScanner) { DeviceScannerView { selection = $0.id } }
        .settingsPresentation($showingSettings)
        .sheet(isPresented: $showingWiFiConnection) { WiFiConnectionView { selection = $0.id } }
        .onAppear { if selection == nil { selection = hub.preferredConnectionID ?? hub.connections.first?.id } }
        .onChange(of: hub.connections.map(\.id)) { _, ids in
            reconcileSelection(with: ids)
        }
    }

    /// Keeps `selection` pointing at a device that still exists. Previously
    /// only a nil selection was ever reassigned, so removing the device that
    /// was currently selected left `selection` holding its dead id —
    /// `selectedConnection` resolved to nil, and on iPhone neither branch of
    /// `stackStyleContent` rendered (blank screen until relaunch).
    private func reconcileSelection(with ids: [UUID]) {
        if let selection, ids.contains(selection) { return }
        let preferred = hub.preferredConnectionID
        selection = (preferred.flatMap { ids.contains($0) ? $0 : nil }) ?? ids.first
    }

    /// iPhone: no NavigationSplitView — each tab owns its own NavigationStack,
    /// so we can go straight to the workspace with the status bar at the top.
    private var stackStyleContent: some View {
        Group {
            if hub.connections.isEmpty {
                ContentUnavailableView {
                    VStack(spacing: 12) {
                        MeshIllustration(size: 120)
                        Text("No Devices").font(.title2.bold())
                    }
                } description: {
                    Text("Add a MeshCore node over Bluetooth, Wi-Fi, or USB.")
                } actions: {
                    VStack(spacing: 12) {
                        Button("Scan for Devices") { showingScanner = true }
                            .buttonStyle(.borderedProminent)
                        Button("Connect by Wi-Fi") { showingWiFiConnection = true }
                        // Without a radio this was the whole app on iPhone:
                        // no way to reach Settings, the User Guide or Report
                        // a Problem (App Review sees exactly this screen).
                        Button("Settings", systemImage: "gear") { showingSettings = true }
                    }
                }
            } else if let connection = selectedConnection {
                DeviceWorkspaceView(connection: connection, selectedTab: $selectedTab)
                    .id(connection.id)
                    .withStatusBar { compact in
                        ConnectionStatusBar(connection: connection, compact: compact, showingSettings: $showingSettings, selection: $selection, showingScanner: $showingScanner, showingWiFiConnection: $showingWiFiConnection)
                    } banner: {
                        PairingRecoveryBanner(connection: connection)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if selection == nil { selection = hub.preferredConnectionID ?? hub.connections.first?.id } }
        .onChange(of: hub.connections.map(\.id)) { _, ids in
            reconcileSelection(with: ids)
        }
        .onReceive(NotificationCenter.default.publisher(for: .swiftMeshAddDevice)) { _ in
            showingScanner = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .swiftMeshWidgetSendAdvertisement)) { _ in
            Task { _ = await DeviceHub.sendForegroundAdvertisement(flood: true) }
        }
        .sheet(isPresented: $showingScanner) { DeviceScannerView { selection = $0.id } }
        .settingsPresentation($showingSettings)
        .sheet(isPresented: $showingWiFiConnection) { WiFiConnectionView { selection = $0.id } }
    }

    /// On macOS and sidebar-style iPad (`PlatformIdiom.wantsSidebarStyle`),
    /// this single list carries BOTH the device switcher and, for whichever
    /// device is selected, its tab list — see WorkspaceTab.swift's header
    /// for why those used to be two separately-scrolling sidebar columns
    /// instead of sections in one. iPhone has no room for a merged sidebar
    /// at all (NavigationSplitView collapses to a single column there), so
    /// it just gets the plain device list and pushes into
    /// DeviceWorkspaceView's own bottom tab bar on selection, same as
    /// before this change.
    @ViewBuilder
    private var sidebar: some View {
        List(selection: $selection) {
            Section("Devices") {
                ForEach(hub.connections) { connection in
                    ConnectionRow(connection: connection)
                        .tag(connection.id)
                        .contextMenu {
                            switch connection.state {
                            case .connected, .connecting, .reconnecting(attempt: _):
                                Button("Disconnect", systemImage: "xmark.circle", role: .destructive) {
                                    Task { await connection.disconnect() }
                                }
                            case .disconnected, .failed:
                                Button("Connect", systemImage: "arrow.triangle.2.circlepath") {
                                    hub.connect(connection)
                                }
                            }
                            Button("Remove Device", systemImage: "trash", role: .destructive) {
                                pendingRemoval = connection
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button("Remove", systemImage: "trash", role: .destructive) {
                                pendingRemoval = connection
                            }
                        }
                }
            }
            if PlatformIdiom.wantsSidebarStyle(horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass), let connection = selectedConnection {
                Section(connection.displayName) {
                    ForEach(WorkspaceTab.order(from: tabOrderRaw)) { tab in
                        Button {
                            selectedTab = tab
                        } label: {
                            HStack {
                                sidebarTabLabel(tab, connection: connection)
                                    .foregroundStyle(tab == selectedTab ? Color.accentColor : .primary)
                                Spacer()
                                if tab == .incident {
                                    let count = openCriticalIncidents.filter { $0.deviceProfileID == connection.profileID }.count
                                    if count > 0 {
                                        Text("\(count)")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 6)
                                            .background(.red, in: Capsule())
                                    }
                                }
                            }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 3)
                                .padding(.horizontal, 4)
                                .background(
                                    tab == selectedTab ? Color.accentColor.opacity(0.16) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        // Tapping a different row directly in this List (the macOS/iPad
        // sidebar path — `ConnectionStatusBar`'s "Switch Device" menu is the
        // other place selection can change) only moved `selection` via the
        // List's own selection binding, leaving the OLD device connected
        // until the person noticed and reconnected the new one by hand.
        // `oldValue != nil` skips the initial nil -> auto-selected-on-launch
        // transition, which DeviceHub.launch() already connects on its own.
        .onChange(of: selection) { oldValue, newValue in
            // A device that's already connecting (e.g. one just picked in the
            // scanner) is safe to pass through: DeviceConnection.connect()
            // ignores a repeat call while an attempt is in flight.
            guard oldValue != nil, let newValue,
                  let newConnection = hub.connections.first(where: { $0.id == newValue })
            else { return }
            hub.connect(newConnection)
        }
        .navigationTitle("SwiftMesh")
        #if os(macOS)
        .listStyle(.sidebar)
        // Keep the device sidebar compact without preventing a user from
        // dragging its divider wider when they need more room.
        .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
        #endif
        #if os(iOS)
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("Scan Bluetooth / USB") {
                        showingScanner = true
                    }
                    Button("Connect by Wi-Fi") {
                        showingWiFiConnection = true
                    }
                } label: {
                    Label("Add device", systemImage: "plus")
                }
            }
            ToolbarItem(placement: .secondaryAction) {
                Button {
                    showingSettings = true
                } label: {
                    Label("Settings", systemImage: "gear")
                }
            }
        }
        #else
        // Mac: Add Device at the foot of the sidebar, like Mail's and
        // Finder's add buttons. In the toolbar it fell into the » overflow
        // menu. Settings is SwiftMesh > Settings… (⌘,).
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MacSidebarFooter(showingScanner: $showingScanner, showingWiFiConnection: $showingWiFiConnection)
        }
        #endif
        .overlay {
            if hub.connections.isEmpty {
                ContentUnavailableView {
                    VStack(spacing: 12) {
                        MeshIllustration(size: 100)
                        Text("No devices").font(.title2.bold())
                    }
                } description: {
                    Text("Add a MeshCore node over Bluetooth, Wi-Fi, or USB.")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .swiftMeshAddDevice)) { _ in
            showingScanner = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .swiftMeshWidgetSendAdvertisement)) { _ in
            Task { _ = await DeviceHub.sendForegroundAdvertisement(flood: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .swiftMeshConnectSelectedDevice)) { _ in
            if let selectedConnection { hub.connect(selectedConnection) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .swiftMeshDisconnectSelectedDevice)) { _ in
            if let selectedConnection { Task { await selectedConnection.disconnect() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .swiftMeshAddWiFiDevice)) { _ in
            showingWiFiConnection = true
        }
    }

    /// On a narrower wide screen (the unfolded iPhone Duo, iPad portrait)
    /// the sidebar stays beside the screen and stays open when a section is
    /// picked, unless the person closes it, which then sticks. The Map is
    /// the exception: it starts with the sidebar hidden, for the map's sake,
    /// and opening it there slides it over the map (DrawerSidebarStyle).
    /// If the person slides the sidebar out themselves (it was hidden, on
    /// the Map or after closing it), picking a section slides it away again.
    private func applyNarrowSidebarVisibility() {
        #if os(iOS)
        guard isNarrowWideScreen else { return }
        guard isUnfoldedDuo else {
            // iPad portrait: the sidebar is a drawer over the screen, and
            // it closes once a section is picked (it used to stay open).
            // Chats and Contacts keep their list column.
            let wanted: NavigationSplitViewVisibility = (selectedTab == .chats || selectedTab == .contacts) ? .doubleColumn : .detailOnly
            DispatchQueue.main.async { withAnimation { columnVisibility = wanted } }
            return
        }
        let retract = sidebarOpenedByUser || selectedTab == .map || sidebarDismissedByUser
        sidebarOpenedByUser = false
        let wanted: NavigationSplitViewVisibility = retract ? .detailOnly : .all
        // A runloop turn later: going between Chats/Contacts (three
        // columns) and any other section swaps the split view, and set in
        // the same update the new one ignored it.
        DispatchQueue.main.async {
            guard columnVisibility != wanted else { return }
            settingSidebarVisibility = true
            withAnimation { columnVisibility = wanted }
            DispatchQueue.main.async { settingSidebarVisibility = false }
        }
        #endif
    }

    /// Notes when the person (not applyNarrowSidebarVisibility) closes the
    /// sidebar, or slides it out while it was hidden.
    /// Only real hidden/shown flips count: the split view also rewrites
    /// the value itself (e.g. swapping to Chats' three columns), and that
    /// mustn't look like the person sliding it out.
    private func sidebarVisibilityChanged(from old: NavigationSplitViewVisibility, to visibility: NavigationSplitViewVisibility) {
        guard isUnfoldedDuo, !settingSidebarVisibility else { return }
        let wasHidden = old == .detailOnly
        let isHidden = visibility == .detailOnly
        guard wasHidden != isHidden else { return }
        if isHidden {
            sidebarOpenedByUser = false
            if selectedTab != .map { sidebarDismissedByUser = true }
        } else {
            sidebarOpenedByUser = true
        }
    }

    private var isNarrowWideScreen: Bool {
        windowWidth > 0 && windowWidth < 1_000
    }

    /// The unfolded iPhone Duo: a narrow wide screen whose system status
    /// bar is a column down the side (see WorkspaceChrome). The stay-open
    /// sidebar is for it alone: on iPad portrait, which is also "narrow",
    /// a docked sidebar squeezed Diagnostics and Device into ~450 pt, and
    /// Chats/Contacts lose their side-by-side columns.
    private var isUnfoldedDuo: Bool {
        isNarrowWideScreen && isSideStatusColumn(windowInsets)
    }

    /// Chats and Contacts get a third column on iPad and the unfolded
    /// iPhone Duo: the list, then what's open from it, each with its own
    /// title bar (see WorkspaceDetailPanes). macOS keeps its own split
    /// inside those screens.
    @ViewBuilder
    private var sidebarSplitView: some View {
        #if os(iOS)
        // Not on a narrower wide screen (unfolded Duo, iPad portrait): with
        // three columns there the split view overrides a request to show the
        // sidebar (.all) back to .doubleColumn, since all three don't fit,
        // so the sidebar couldn't stay open. Two columns there, with the
        // list and conversation stacked in the detail.
        if (selectedTab == .chats || selectedTab == .contacts), !isUnfoldedDuo,
           let connection = selectedConnection, let services = hub.services(for: connection) {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebar
            } content: {
                detail
                    .environment(\.workspaceDetailSelection, detailSelection)
                    .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 420)
            } detail: {
                if selectedTab == .chats {
                    ConversationDetailPane(connection: connection, services: services, selection: detailSelection)
                } else {
                    ContactDetailPane(connection: connection, services: services, selection: detailSelection)
                }
            }
            .onChange(of: selection) { detailSelection = WorkspaceDetailSelection() }
            .modifier(NarrowSplitViewStyle(isNarrow: isNarrowWideScreen, isDocked: isUnfoldedDuo, isMap: false))
        } else {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebar
            } detail: {
                detail
            }
            // Beside the screen, so it can stay open; over it on the Map,
            // where it starts hidden and the map keeps its full width.
            .modifier(NarrowSplitViewStyle(isNarrow: isNarrowWideScreen, isDocked: isUnfoldedDuo, isMap: selectedTab == .map))
        }
        #else
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        #endif
    }

    @ViewBuilder
    private var detail: some View {
        if let connection = selectedConnection {
            if let services = hub.services(for: connection) {
                WorkspaceTabContent(tab: selectedTab, connection: connection, services: services)
                    .id(connection.id)
                    .withStatusBar { compact in
                        ConnectionStatusBar(connection: connection, compact: compact, showingSettings: $showingSettings, selection: $selection, showingScanner: $showingScanner, showingWiFiConnection: $showingWiFiConnection)
                    } banner: {
                        PairingRecoveryBanner(connection: connection)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    #if os(macOS)
                    .navigationSubtitle(macConnectionSubtitle(connection))
                    #endif
            } else {
                ContentUnavailableView("No services", systemImage: "exclamationmark.triangle")
            }
        } else {
            #if os(macOS)
            if hub.connections.isEmpty {
                MacWelcomeView(showingScanner: $showingScanner, showingWiFiConnection: $showingWiFiConnection)
            } else {
                ContentUnavailableView("Select a device", systemImage: "point.3.connected.trianglepath.dotted")
            }
            #else
            ContentUnavailableView("Select a device", systemImage: "point.3.connected.trianglepath.dotted")
            #endif
        }
    }

    private var selectedConnection: DeviceConnection? {
        hub.connections.first(where: { $0.id == selection })
    }

    /// Device carries the connection ring here too, as in the iPhone tab
    /// bar (DeviceWorkspaceView).
    @ViewBuilder
    private func sidebarTabLabel(_ tab: WorkspaceTab, connection: DeviceConnection) -> some View {
        #if canImport(UIKit)
        if tab == .device, let icon = ConnectionTabIcon.image(color: ConnectionTabIcon.color(for: connection.state)) {
            Label {
                Text(tab.title)
            } icon: {
                Image(uiImage: icon).resizable().scaledToFit().frame(width: 26, height: 26)
            }
            .accessibilityValue(ConnectionTabIcon.accessibilityValue(for: connection.state))
        } else {
            Label(tab.title, systemImage: tab.systemImage)
        }
        #else
        Label(tab.title, systemImage: tab.systemImage)
        #endif
    }
}

private struct WiFiConnectionView: View {
    // Not @Environment(DeviceHub.self) — this view is presented via the same
    // ConnectionStatusBar menu sheet path confirmed live to fatal-error on
    // that lookup for AppSettingsView (see DeviceHub.shared's doc comment).
    private var hub: DeviceHub { DeviceHub.shared! }
    @Environment(\.dismiss) private var dismiss
    /// Called with the connection that was just started, so the app switches
    /// to it instead of staying on whichever device was selected before.
    var onConnect: (DeviceConnection) -> Void = { _ in }

    @State private var host = ""
    @State private var port = "5000"
    @State private var displayName = ""
    @State private var validationMessage: String?
    /// Wi-Fi companions announcing themselves over mDNS (firmware v1.19).
    @State private var browser = MeshCoreServiceBrowser()
    #if os(iOS)
    @FocusState private var portFieldFocused: Bool
    #endif

    var body: some View {
        NavigationStack {
            Form {
                discoveredSection
                Section("MeshCore Wi-Fi Node") {
                    TextField("Host name or IP address", text: $host)
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    #endif
                    TextField("TCP port", text: $port)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        .focused($portFieldFocused)
                        .toolbar {
                            // .numberPad has no Return key — without this,
                            // there is no way to dismiss it at all. Confirmed
                            // live: a tester got stuck unable to leave this
                            // screen.
                            ToolbarItemGroup(placement: .keyboard) {
                                Spacer()
                                Button("Done") { portFieldFocused = false }
                            }
                        }
                        #endif
                    TextField("Display name (optional)", text: $displayName)
                }

                Section {
                    Text("Use the TCP host and port exposed by the MeshCore companion firmware on your local network. This endpoint is remembered and reconnects with your other saved devices.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let validationMessage {
                    Section {
                        Text(validationMessage)
                            .foregroundStyle(Color.accessibleError)
                    }
                }
            }
            .navigationTitle("Connect by Wi-Fi")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") { connect() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #endif
    }

    private var discoveredSection: some View {
        Section {
            if browser.companions.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(browser.failure ?? String(localized: "Looking for Wi-Fi nodes…"))
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(browser.companions) { companion in
                Button {
                    guard let resolvedHost = companion.host, let resolvedPort = companion.port else { return }
                    host = resolvedHost
                    port = String(resolvedPort)
                    if displayName.isEmpty { displayName = companion.displayName }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(companion.displayName)
                        Text([companion.host, companion.firmwareVersion].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(companion.host == nil)
            }
        } header: {
            Text("On This Network")
        } footer: {
            Text("Nodes with firmware v1.19 or later that announce themselves on the local network. Tap one to fill in its address.")
        }
        .onAppear { browser.start() }
        .onDisappear { browser.stop() }
    }

    private func connect() {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            validationMessage = "Enter a host name or IP address."
            return
        }
        guard let tcpPort = UInt16(port) else {
            validationMessage = "Enter a TCP port between 1 and 65535."
            return
        }
        onConnect(hub.connectWiFi(host: trimmedHost, port: tcpPort, name: displayName))
        dismiss()
    }
}

/// Renders the shared toast above this view's content. RootView carries it
/// for the main window, but a sheet covers RootView's overlay entirely —
/// every toast fired from a sheet (repeater admin, channels, settings, CLI
/// console) rendered invisibly underneath it. Attach this to each
/// toast-emitting sheet's root so feedback appears on whatever surface is
/// frontmost.
struct ActionToastSurface: ViewModifier {
    private let actionToast = ActionToastCenter.shared

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let message = actionToast.message {
                    ActionToast(message: message) {
                        actionToast.dismiss()
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: actionToast.message)
    }
}

extension View {
    func actionToastSurface() -> some View {
        modifier(ActionToastSurface())
    }
}

struct ActionToast: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        Button(action: dismiss) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(message)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .modifier(ToastBackground())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: message))
        .accessibilityHint("Dismiss")
    }
}

private struct LockedView: View {
    let isUnlocking: Bool
    let onUnlock: () -> Void
    /// Scales with Dynamic Type instead of a fixed 48pt, matching the
    /// jump-to-latest icon's ScaledMetric treatment in ChatDetailView.
    @ScaledMetric(relativeTo: .largeTitle) private var lockIconSize: CGFloat = 48

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill")
                .font(.system(size: lockIconSize))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("SwiftMesh is locked").font(.title2.bold())
            Button(isUnlocking ? "Unlocking…" : "Unlock", action: onUnlock)
                .buttonStyle(.borderedProminent)
                .disabled(isUnlocking)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

    private struct ConnectionRow: View {
    let connection: DeviceConnection

    var body: some View {
        HStack {
            Image(systemName: statusIcon)
                .foregroundStyle(statusColor)
            VStack(alignment: .leading) {
                Text(connection.displayName)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if connection.needsPairingRecovery {
                    Text("Pairing recovery needed")
                        .font(.caption)
                        .foregroundStyle(Color.accessibleWarning)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else if let model = connection.deviceInfo?.model {
                    Text(model)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusIcon: String {
        switch connection.state {
        case .connected: "checkmark.circle.fill"
        case .connecting, .reconnecting(attempt: _):
            "arrow.triangle.2.circlepath"
        case .failed: "exclamationmark.triangle.fill"
        case .disconnected: "circle"
        }
    }

    private var statusColor: Color {
        switch connection.state {
        case .connected: .green
        case .connecting, .reconnecting(attempt: _):
            .orange
        case .failed: .red
        case .disconnected: .secondary
        }
    }
}

/// Persistent strip above every workspace screen (Chats, Contacts, Map,
/// Diagnostics, Device) so the connection state and which companion it's
/// for stay visible without switching back to the device list — this used
/// to only be visible in the sidebar's ConnectionRow, which iPhone leaves
/// behind entirely once a device is selected.
private struct ConnectionStatusBar: View {
    @Environment(DeviceHub.self) private var hub
    let connection: DeviceConnection
    @Binding var showingSettings: Bool
    @Binding var selection: DeviceConnection.ID?
    @Binding var showingScanner: Bool
    @Binding var showingWiFiConnection: Bool
    @Environment(\.modelContext) private var modelContext
    /// Just the number. This used to be a `@Query` that materialised every
    /// unread `PersistedMessage` object (text, image data and all) purely to
    /// call `.count` on the array, re-fetching the lot on every store
    /// change. A `fetchCount` is a `SELECT COUNT(*)`; it re-runs on each
    /// save notification, which is the same cadence `@Query` refreshed at.
    @State private var unreadCount = 0
    @State private var unreadRefresh = UnreadRefresh()
    @State private var pendingRemoval: DeviceConnection?
    /// A toolbar button holding the menu, used where the strip isn't shown
    /// (see WorkspaceChrome); otherwise the full strip.
    let compact: Bool

    init(connection: DeviceConnection, compact: Bool = false, showingSettings: Binding<Bool>, selection: Binding<DeviceConnection.ID?>, showingScanner: Binding<Bool>, showingWiFiConnection: Binding<Bool>) {
        self.connection = connection
        self.compact = compact
        self._showingSettings = showingSettings
        self._selection = selection
        self._showingScanner = showingScanner
        self._showingWiFiConnection = showingWiFiConnection
    }

    private func refreshUnreadCount() {
        // The same total as the app icon badge: muted conversations don't
        // count, Mentions Only ones count mentions (see UnreadCounter).
        unreadCount = UnreadCounter.alertingUnreadCount(profileID: connection.profileID, modelContext: modelContext)
    }

    var body: some View {
        Group {
            if compact { compactBody } else { stripBody }
        }
        .animation(.easeInOut(duration: 0.4), value: connection.state)
        .removeDeviceConfirmation($pendingRemoval)
        .onAppear { refreshUnreadCount() }
        .onChange(of: connection.profileID) { _, _ in
            unreadRefresh.cancel()
            refreshUnreadCount()
        }
        .onReceive(NotificationCenter.default.publisher(for: .swiftMeshReadThroughEnd)) { note in
            guard note.object as? String == connection.profileID else { return }
            unreadRefresh.cancel()
            refreshUnreadCount()
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { note in
            guard note.affectsUnreadCounts else { return }
            unreadRefresh.schedule(after: .milliseconds(300)) { refreshUnreadCount() }
        }
        .onDisappear { unreadRefresh.cancel() }
    }

    /// The strip's menu as a toolbar button: the status icon in the
    /// connection colour.
    private var compactBody: some View {
        Menu {
            menuContent
        } label: {
            Label {
                Text("Connection")
            } icon: {
                statusSymbol
            }
        }
        .accessibilityLabel("\(statusText), \(connection.displayName)")
    }

    private var stripBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Line 1: status dot · device name (tap → full menu) · unread badge
            HStack(spacing: 8) {
                statusSymbol
                Menu {
                    menuContent
                } label: {
                    HStack(spacing: 6) {
                        Text(statusText)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(statusColor)
                            // One line even in a narrow split-view column,
                            // where "Reconnecting (attempt 1)…" broke over
                            // three lines.
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text(connection.displayName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    // The text/chevron alone sized a tap target too small to
                    // reliably hit — confirmed live as a usability complaint.
                    // Padding the label (not just the glyphs within it) and
                    // giving it an explicit content shape makes the whole
                    // strip tappable, not just the characters themselves.
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
                if unreadCount > 0 {
                    Label("\(unreadCount)", systemImage: "bubble.left.fill")
                        .font(.subheadline.bold())
                        .contentTransition(.numericText())
                        .animation(.snappy, value: unreadCount)
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
            }
            // Line 2: radio parameters + hardware identity (only once selfInfo loads)
            if let selfInfo = connection.selfInfo {
                HStack {
                    Text(radioLine(selfInfo))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    let hw = hardwareLine(selfInfo)
                    if !hw.isEmpty {
                        Text(hw)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    if let battery = connection.batteryInfo, battery.level > 0 {
                        // A plain battery outline, no fill level: the app
                        // shows raw volts and never guesses a percentage,
                        // which a filled icon would imply.
                        Label {
                            Text(Measurement(value: Double(battery.level) / 1000, unit: UnitElectricPotentialDifference.volts),
                                 format: .measurement(width: .abbreviated, numberFormatStyle: .number.precision(.fractionLength(2))))
                                .contentTransition(.numericText())
                        } icon: {
                            Image(systemName: "battery.100percent").symbolRenderingMode(.hierarchical).foregroundStyle(.secondary)
                        }
                        .labelStyle(.titleAndIcon)
                        .fixedSize()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(StatusBarBackground(tint: statusColor))
    }

    @ViewBuilder
    private var menuContent: some View {
        // Device switching — only shown when more than one companion is connected.
        if hub.connections.count > 1 {
            Section("Switch Device") {
                ForEach(hub.connections) { conn in
                    Button {
                        selection = conn.id
                        // Picking a different device here means "use this one
                        // now" — previously this only swapped which
                        // connection's data was displayed, leaving the OLD
                        // device still connected until the person noticed and
                        // tapped Connect/Reconnect on the new one by hand.
                        // hub.connect(_:) is the one funnel that disconnects
                        // every other connection before connecting this one,
                        // same as tapping Connect on a saved-but-disconnected
                        // device elsewhere in the app.
                        if conn.id != connection.id {
                            hub.connect(conn)
                        }
                    } label: {
                        if conn.id == connection.id {
                            Label(conn.displayName, systemImage: "checkmark")
                        } else {
                            Text(conn.displayName)
                        }
                    }
                }
            }
        }
        // Add a new companion node.
        Section {
            Button("Scan for Devices", systemImage: "antenna.radiowaves.left.and.right") {
                showingScanner = true
            }
            Button("Connect by Wi-Fi", systemImage: "wifi") {
                showingWiFiConnection = true
            }
        }
        // App-wide settings.
        Button("Settings", systemImage: "gear") {
            showingSettings = true
        }
        // Current device management.
        Section {
            if isDisconnectedOrFailed {
                Button("Reconnect", systemImage: "arrow.triangle.2.circlepath") {
                    hub.connect(connection)
                }
            } else {
                Button("Disconnect", systemImage: "xmark.circle", role: .destructive) {
                    Task { await connection.disconnect() }
                }
            }
            Button("Remove Device", systemImage: "trash", role: .destructive) {
                pendingRemoval = connection
            }
        }
    }

    /// Radio operating parameters: frequency, SF, bandwidth, TX power.
    private func radioLine(_ selfInfo: SelfInfo) -> String {
        var parts: [String] = []
        if selfInfo.radioFrequency > 0 {
            parts.append(String(format: "%.4g MHz", selfInfo.radioFrequency))
        }
        if selfInfo.radioSpreadingFactor > 0 {
            parts.append("SF\(selfInfo.radioSpreadingFactor)")
        }
        if selfInfo.radioBandwidth > 0 {
            parts.append("\(Int(selfInfo.radioBandwidth))kHz")
        }
        parts.append("\(selfInfo.txPower) dBm")
        return parts.joined(separator: " · ")
    }

    /// Hardware identity: mesh node name (if different from display name),
    /// hardware model, firmware version, and battery voltage.
    private func hardwareLine(_ selfInfo: SelfInfo) -> String {
        var parts: [String] = []
        // Mesh name the radio broadcasts — show when it differs from the
        // user-assigned display name so both identities are visible at once.
        if !selfInfo.name.isEmpty, selfInfo.name != connection.displayName {
            parts.append(selfInfo.name)
        }
        if let info = connection.deviceInfo {
            parts.append(compactModel(info.model))
            if !info.version.isEmpty {
                parts.append("v\(info.version)")
            }
        }
        return parts.joined(separator: " · ")
    }

    /// Strips parenthetical suffixes from model names that are too verbose
    /// for the status bar (e.g., "Heltec WiFi LoRa 32 V3 (with Wifi)" → "Heltec WiFi LoRa 32 V3").
    private func compactModel(_ model: String) -> String {
        if let paren = model.firstIndex(of: "(") {
            return String(model[model.startIndex..<paren]).trimmingCharacters(in: .whitespaces)
        }
        return model
    }

    private var isDisconnectedOrFailed: Bool {
        switch connection.state {
        case .disconnected, .failed: return true
        default: return false
        }
    }

    /// An antenna that pulses while connecting, a warning on failure, and a
    /// struck-through antenna when disconnected.
    @ViewBuilder
    private var statusSymbol: some View {
        let symbol: String = switch connection.state {
        case .connected, .connecting, .reconnecting: "antenna.radiowaves.left.and.right"
        case .failed: "exclamationmark.triangle.fill"
        case .disconnected: "antenna.radiowaves.left.and.right.slash"
        }
        let isConnecting: Bool = switch connection.state {
        case .connecting, .reconnecting: true
        default: false
        }
        Image(systemName: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(statusColor)
            .contentTransition(.symbolEffect(.replace))
            .symbolEffect(.variableColor.iterative.reversing, isActive: isConnecting)
            .frame(width: 22)
            .accessibilityHidden(true)
    }

    private var statusText: String {
        switch connection.state {
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case let .reconnecting(attempt): "Reconnecting (attempt \(attempt))…"
        case .failed: "Connection failed"
        case .disconnected: "Disconnected"
        }
    }

    private var statusColor: Color {
        switch connection.state {
        case .connected: .green
        case .connecting, .reconnecting: .orange
        case .failed: .red
        case .disconnected: .secondary
        }
    }
}

/// Kept separate so progress updates redraw only the banner.
struct SyncProgressBanner: View {
    let connection: DeviceConnection

    var body: some View {
        let progress = connection.syncProgress
        if connection.hasUnsavedIncomingMessages {
            Label("Incoming messages could not be saved. Keep the app open while it retries.", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(.regularMaterial)
        } else if connection.state == .connected, progress.isActive {
            HStack(spacing: 8) {
                if progress.isSyncingContacts, let total = progress.contactsTotal, total > 0 {
                    ProgressView(value: Double(progress.contactsLoaded), total: Double(total))
                        .frame(maxWidth: 60)
                } else {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text("Syncing with radio…")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 4)
                Text(progressText(progress))
                    .font(.caption.monospacedDigit())
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(.regularMaterial)
            .accessibilityElement(children: .combine)
        }
    }

    private func progressText(_ progress: ConnectionSyncProgress) -> String {
        var parts: [String] = []
        if progress.isSyncingContacts {
            if let total = progress.contactsTotal, total > 0 {
                parts.append("Contacts \(progress.contactsLoaded)/\(total)")
            } else {
                parts.append("Loading contacts…")
            }
        }
        if progress.isSyncingMessages {
            parts.append(progress.messagesLoaded > 0 ? "Messages: \(progress.messagesLoaded)" : "Checking messages…")
        }
        return parts.isEmpty ? "Syncing…" : parts.joined(separator: " · ")
    }
}

private struct PairingRecoveryBanner: View {
    @Environment(DeviceHub.self) private var hub
    let connection: DeviceConnection

    var body: some View {
        if connection.needsPairingRecovery {
            VStack(alignment: .leading, spacing: 10) {
                Text("Pairing recovery needed")
                    .font(.headline)
                Text("This device has removed pairing information. Turn Bluetooth off/on, forget this node in iOS Bluetooth settings, re-pair it, then retry.")
                    .font(.caption)
                    .foregroundStyle(Color.accessibleWarning)
                Button("Retry Connection") {
                    hub.connect(connection)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isConnectingOrReconnecting)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(PairingBannerBackground())
        }
    }

    private var isConnectingOrReconnecting: Bool {
        switch connection.state {
        case .connecting, .reconnecting(attempt: _):
            return true
        case .connected, .failed, .disconnected:
            return false
        }
    }
}

/// Liquid Glass for the toast where available (glass draws its own edge and
/// depth); otherwise the material capsule with an outline and shadow.
private struct ToastBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *) {
            content.glassBackground(in: Capsule(), interactive: true)
        } else {
            content
                .background(.regularMaterial, in: Capsule())
                .overlay {
                    Capsule().stroke(.quaternary, lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
        }
    }
}

private extension View {
    /// Puts the connection status (and pairing banner) around a workspace
    /// screen. See WorkspaceChrome.
    func withStatusBar<Bar: View, Banner: View>(
        @ViewBuilder _ bar: @escaping (_ compact: Bool) -> Bar,
        @ViewBuilder banner: () -> Banner
    ) -> some View {
        WorkspaceChrome(content: self, bar: bar, banner: banner())
    }
}

/// Where the connection status goes. Normally a strip stacked above the
/// screen. Stacked, not floated with `safeAreaBar`: each tab's navigation
/// bar ignores a bar placed over the whole TabView, so the floating version
/// covered the screen titles and toolbar buttons (confirmed on device).
///
/// When the system status bar is a column down the right edge instead of a
/// row across the top (iPhone Duo: a wide trailing safe area, nothing on
/// top), the strip cost a whole row above every screen. There it's left
/// out: the Device tab's icon in that column shows the connection with a
/// coloured ring (DeviceWorkspaceView), and the strip's menu becomes a
/// button in the Device tab's toolbar (`connectionMenuButton`). A capsule
/// in the title row was tried first and covered the Contacts title.
private struct WorkspaceChrome<Content: View, Bar: View, Banner: View>: View {
    let content: Content
    let bar: (_ compact: Bool) -> Bar
    let banner: Banner
    @State private var insets = EdgeInsets()
    /// Measured on the whole window by RootView: a split view's list column
    /// doesn't reach the screen's right edge, so its own insets never show
    /// the status column (the strip came back there on the unfolded Duo).
    @Environment(\.windowHasSideStatusColumn) private var windowHasSideStatusColumn

    /// A trailing inset much wider than the leading one rules out an
    /// ordinary iPhone in landscape (insets on both sides, and the Dynamic
    /// Island in one of them). The top inset isn't checked: unfolded, the
    /// Duo uses the sidebar layout, where this screen starts below the
    /// detail column's own title bar, and requiring a zero top inset there
    /// brought the strip back (reported from the device).
    private var hasSideStatusColumn: Bool {
        #if os(iOS)
        windowHasSideStatusColumn || isSideStatusColumn(insets)
        #else
        false
        #endif
    }

    var body: some View {
        #if os(macOS)
        // Mac: no iPhone-style strip above every screen. The connection
        // lives in the window toolbar (status colour + menu); the device
        // name and state are the window subtitle (macConnectionSubtitle).
        VStack(spacing: 0) {
            banner
            content
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { bar(true) }
        }
        #else
        VStack(spacing: hasSideStatusColumn ? 0 : 6) {
            if !hasSideStatusColumn { bar(false) }
            banner
            content
                .environment(\.connectionMenuButton, hasSideStatusColumn ? AnyView(bar(true)) : nil)
        }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insets = $0 }
        #endif
    }
}

/// On a narrower wide screen (unfolded iPhone Duo, iPad portrait):
/// `.balanced` keeps the sidebar beside the screen, so it can stay open;
/// on the Map, `.prominentDetail` slides it over the map instead. It has to
/// be explicit: the default (`.automatic`) resolves to the slide-over style
/// at this width, which also closes on every tap, so leaving it unset made
/// the stay-open behaviour do nothing. Wider screens keep the default.
private struct NarrowSplitViewStyle: ViewModifier {
    let isNarrow: Bool
    /// The unfolded Duo: sidebar beside the screen except on the Map.
    let isDocked: Bool
    let isMap: Bool

    func body(content: Content) -> some View {
        if isDocked && !isMap {
            content.navigationSplitViewStyle(.balanced)
        } else if isNarrow {
            // iPad portrait, and the Duo's Map: a drawer over the screen.
            content.navigationSplitViewStyle(.prominentDetail)
        } else {
            content
        }
    }
}

/// The system status bar is a column down the right edge (iPhone Duo).
private func isSideStatusColumn(_ insets: EdgeInsets) -> Bool {
    insets.trailing >= 44 && insets.trailing - insets.leading >= 30
}

extension EnvironmentValues {
    /// See WorkspaceChrome.
    @Entry var windowHasSideStatusColumn = false
    /// The connection menu as a toolbar button, set when the status strip
    /// isn't shown (see WorkspaceChrome); the Device tab puts it in its
    /// toolbar so Settings and device switching stay reachable.
    @Entry var connectionMenuButton: AnyView? = nil
}

/// Glass card for the status strip where available, inset from the screen
/// edges; otherwise the full-width bar background it had before.
private struct StatusBarBackground: ViewModifier {
    /// The connection-state color, as a faint wash so the strip reads
    /// green/amber/grey at a glance.
    var tint: Color = .clear

    func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *) {
            content
                .glassEffect(.regular.tint(tint.opacity(0.16)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.horizontal, 10)
                .padding(.top, 4)
        } else {
            content.background(.bar).background(tint.opacity(0.10))
        }
    }
}

/// Orange-tinted glass card for the pairing banner where available (it
/// floats over scrolling content there, so it needs a real backing);
/// otherwise the faint orange strip it had before.
private struct PairingBannerBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *) {
            content
                .glassEffect(.regular.tint(.orange.opacity(0.35)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.horizontal, 10)
        } else {
            content.background(.orange.opacity(0.1))
        }
    }
}

extension View {
    /// The connection menu (status, Settings, add/switch device) as a
    /// toolbar button on a tab's main screen, where the status strip is
    /// left out (iPhone Duo's side status column, see WorkspaceChrome).
    /// Every tab needs it: only Device had it, so Settings was unreachable
    /// from the others. Apply inside the tab's NavigationStack.
    func connectionMenuToolbar() -> some View {
        modifier(ConnectionMenuToolbar())
    }
}

private struct ConnectionMenuToolbar: ViewModifier {
    @Environment(\.connectionMenuButton) private var connectionMenuButton

    func body(content: Content) -> some View {
        content.toolbar {
            if let connectionMenuButton {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) { connectionMenuButton }
                #else
                ToolbarItem(placement: .primaryAction) { connectionMenuButton }
                #endif
            }
        }
    }
}
