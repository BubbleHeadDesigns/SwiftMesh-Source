//
//  DeviceWorkspaceView.swift
//  SwiftMesh
//
//  Everything for one connected device, tabbed — iPhone only. macOS and
//  iPadOS render the same six WorkspaceTab screens through RootView's
//  single merged sidebar instead (see WorkspaceTab.swift's header for why
//  wrapping them in a second `TabView(.sidebarAdaptable)` here, on top of
//  RootView's own device-picker sidebar, doesn't work). iPhone has no
//  sidebar to merge into, so a plain bottom tab bar is still the right
//  call there.
//

import SwiftUI
import SwiftData
import MeshCore
#if canImport(UIKit)
import UIKit
#endif

struct DeviceWorkspaceView: View {
    let connection: DeviceConnection
    @Environment(DeviceHub.self) private var hub
    /// Owned by RootView and shared with its wide (sidebar) layout, so
    /// folding or unfolding the iPhone Duo keeps the screen you were on.
    /// Each layout used to keep its own, and unfolding reset to Chats.
    @Binding var selectedTab: WorkspaceTab
    @Query private var openCriticalIncidents: [MECPIncident]

    private var services: DeviceServices? { hub.services(for: connection) }

    /// Settings › Appearance › Tab Order (see WorkspaceTab.defaultOrder).
    /// An iPhone tab bar shows four tabs plus "More".
    @AppStorage(WorkspaceTab.orderKey) private var tabOrderRaw = ""

    init(connection: DeviceConnection, selectedTab: Binding<WorkspaceTab>) {
        self.connection = connection
        _selectedTab = selectedTab
        let profileID = connection.profileID
        _openCriticalIncidents = Query(filter: #Predicate<MECPIncident> {
            $0.deviceProfileID == profileID && $0.isResolved == false && $0.severityRawValue <= 1
        })
    }

    var body: some View {
        if let services {
            TabView(selection: $selectedTab) {
                ForEach(WorkspaceTab.order(from: tabOrderRaw)) { tab in
                    Tab(value: tab) {
                        DeferredWorkspaceTabContent(
                            isActive: selectedTab == tab,
                            tab: tab,
                            connection: connection,
                            services: services
                        )
                    } label: {
                        tabLabel(tab)
                    }
                    .badge(tab == .incident ? openCriticalIncidents.count : 0)
                }
            }
            // Rebuilt when the order changes: reordering the tabs in place
            // left the tab bar showing each position's old icon (Chats drew
            // the Contacts icon after Map moved to the top; seen on the
            // simulator). The selection lives outside, so it's kept.
            .id(tabOrderRaw)
            .onReceive(NotificationCenter.default.publisher(for: .swiftMeshSelectWorkspaceTab)) { notification in
                if let tab = notification.object as? WorkspaceTab { selectedTab = tab }
            }
            .onReceive(NotificationCenter.default.publisher(for: .swiftMeshNavigateToThread)) { notification in
                guard let info = notification.object as? MessageNotificationInfo,
                      info.deviceProfileID == connection.profileID else { return }
                selectedTab = .chats
            }
        } else {
            ContentUnavailableView("No services", systemImage: "exclamationmark.triangle")
        }
    }
}

extension DeviceWorkspaceView {
    /// The Device tab's icon carries the connection state as a coloured
    /// ring, so it shows in the tab column where the status strip isn't
    /// drawn (iPhone Duo; see RootView's WorkspaceChrome).
    @ViewBuilder
    private func tabLabel(_ tab: WorkspaceTab) -> some View {
        #if canImport(UIKit)
        if tab == .device, let icon = ConnectionTabIcon.image(color: ConnectionTabIcon.color(for: connection.state)) {
            Label {
                Text(tab.title)
            } icon: {
                Image(uiImage: icon)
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

#if canImport(UIKit)
/// The ringed antenna for the Device tab, drawn in its own colours (a tab
/// bar would otherwise tint a symbol image one flat colour).
@MainActor
enum ConnectionTabIcon {
    private static var cache: [String: UIImage] = [:]

    static func color(for state: ConnectionState) -> Color {
        switch state {
        case .connected: .green
        case .connecting, .reconnecting: .orange
        case .disconnected, .failed: .red
        }
    }

    static func accessibilityValue(for state: ConnectionState) -> Text {
        switch state {
        case .connected: Text("Connected")
        case .connecting, .reconnecting: Text("Connecting")
        case .disconnected, .failed: Text("Not connected")
        }
    }

    static func image(color: Color) -> UIImage? {
        let key = color.description
        if let cached = cache[key] { return cached }
        let view = ZStack {
            Circle().strokeBorder(color, lineWidth: 2.5)
            // As large as the ring allows, to match the neighbouring tab
            // icons (about 28 pt) as closely as a ringed glyph can.
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(color)
        }
        .frame(width: 34, height: 34)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        let image = renderer.uiImage?.withRenderingMode(.alwaysOriginal)
        cache[key] = image
        return image
    }
}
#endif

/// A TabView evaluates every tab's lightweight wrapper at launch, but only
/// the selected wrapper creates its real screen. This keeps MapKit, charts,
/// diagnostics, and settings queries out of the first chat frame.
private struct DeferredWorkspaceTabContent: View {
    let isActive: Bool
    let tab: WorkspaceTab
    let connection: DeviceConnection
    let services: DeviceServices

    /// Set once this tab has actually been on screen. With six tabs the
    /// iPhone tab bar shows a More list, and picking a tab from it doesn't
    /// reliably update the TabView's selection, so `isActive` stayed false
    /// and the tab showed only the blank placeholder (seen on device with
    /// More > Diagnostics). The placeholder appearing is proof the tab is
    /// showing, whatever the selection says.
    @State private var hasAppeared = false
    /// Counts each time this tab is switched to, so its main screen can
    /// scroll back to the top (see scrollsToTopOnTabSelection).
    @State private var selectionCount = 0

    var body: some View {
        Group {
            if isActive || hasAppeared {
                WorkspaceTabContent(tab: tab, connection: connection, services: services)
                    .onAppear { hasAppeared = true }
            } else {
                Color.clear
                    .onAppear { hasAppeared = true }
            }
        }
        .environment(\.workspaceTabSelectionCount, selectionCount)
        .onChange(of: isActive) { _, active in
            if active { selectionCount += 1 }
        }
    }
}
