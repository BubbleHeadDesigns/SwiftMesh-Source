//
//  WorkspaceTab.swift
//  SwiftMesh
//
//  The five top-level sections for one connected device (Chats, Contacts,
//  Map, Diagnostics, Device). Factored out of DeviceWorkspaceView so the
//  same tab content can be driven two different ways: a plain bottom
//  TabView on iPhone, and a single merged sidebar list on macOS/iPad (see
//  RootView) — previously both wrapped the same five screens in a second,
//  nested `TabView(.sidebarAdaptable)`, which rendered as its OWN sidebar
//  column stacked on top of RootView's device-picker column. Confirmed
//  live: that produced two near-empty sidebar columns eating most of the
//  window, with the selected tab's own navigationTitle ("Chats") bubbling
//  up to sit directly above the tab list itself — reading as if "Chats"
//  were a section header for a list that actually contained every tab,
//  not messages. One sidebar, not two.
//

import SwiftUI

enum WorkspaceTab: String, CaseIterable, Identifiable {
    case chats, contacts, map, diagnostics, incident, device

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chats: "Chats"
        case .contacts: "Contacts"
        case .map: "Map"
        case .diagnostics: "Diagnostics"
        case .incident: "Incident"
        case .device: "Device"
        }
    }

    var systemImage: String {
        switch self {
        case .chats: "bubble.left.and.bubble.right"
        case .contacts: "person.2"
        case .map: "map"
        case .diagnostics: "waveform.path.ecg"
        case .incident: "light.beacon.max.fill"
        case .device: "antenna.radiowaves.left.and.right"
        }
    }

    /// Settings › Appearance › Tab Order, as comma-separated raw values.
    static let orderKey = "workspaceTabOrder"

    /// Device fourth so its connection ring stays on screen on a phone
    /// that shows four tabs plus More (the user chose this over keeping
    /// Incident visible, 2026-12-01).
    static let defaultOrder: [WorkspaceTab] = [.chats, .contacts, .map, .device, .incident, .diagnostics]

    /// The saved order, ignoring unknown or repeated names and adding any
    /// tab it doesn't mention (one added in a later version) at the end.
    static func order(from stored: String) -> [WorkspaceTab] {
        var result: [WorkspaceTab] = []
        for name in stored.split(separator: ",") {
            if let tab = WorkspaceTab(rawValue: String(name)), !result.contains(tab) { result.append(tab) }
        }
        result += defaultOrder.filter { !result.contains($0) }
        return result
    }

    static func stored(_ order: [WorkspaceTab]) -> String {
        order.map(\.rawValue).joined(separator: ",")
    }
}

/// Settings › Appearance › Tab Order: drag the tabs into the order wanted.
/// On iPhone the first four sit in the tab bar and the rest under More.
struct TabOrderSettingsView: View {
    @AppStorage(WorkspaceTab.orderKey) private var orderRaw = ""

    private var order: [WorkspaceTab] { WorkspaceTab.order(from: orderRaw) }

    var body: some View {
        List {
            Section {
                ForEach(order) { tab in
                    Label(LocalizedStringKey(tab.title), systemImage: tab.systemImage)
                }
                .onMove { source, destination in
                    var reordered = order
                    reordered.move(fromOffsets: source, toOffset: destination)
                    orderRaw = WorkspaceTab.stored(reordered)
                }
            } footer: {
                #if os(iOS)
                Text("Drag the handles to reorder. On iPhone the first four show in the tab bar and the rest are under More.")
                #else
                Text("Drag to reorder the sections in the sidebar.")
                #endif
            }
            Section {
                Button("Restore Default Order") { orderRaw = "" }
                    .disabled(order == WorkspaceTab.defaultOrder)
            }
        }
        #if os(iOS)
        .environment(\.editMode, .constant(.active))
        #endif
        .navigationTitle("Tab Order")
    }
}

/// Renders the content for one `WorkspaceTab` of one connected device.
struct WorkspaceTabContent: View {
    let tab: WorkspaceTab
    let connection: DeviceConnection
    let services: DeviceServices

    var body: some View {
        switch tab {
        case .chats:
            ChatsListView(connection: connection, services: services)
        case .contacts:
            ContactsListView(connection: connection, services: services)
        case .map:
            MapTabView(connection: connection, services: services)
        case .diagnostics:
            DiagnosticsView(connection: connection, services: services)
        case .incident:
            IncidentView(connection: connection, services: services)
        case .device:
            DeviceTabView(connection: connection, services: services)
        }
    }
}

extension EnvironmentValues {
    /// Goes up by one each time the tab this view is in is switched to.
    @Entry var workspaceTabSelectionCount = 0
}

extension View {
    /// Scrolls this List or Form back to the top whenever its tab is
    /// switched to, and whenever `section` changes (a screen's segmented
    /// sections share one Form, so each used to open at the last one's
    /// scroll offset). TabView keeps every tab's screen alive, so each one
    /// also reopened wherever it had last been scrolled. Apply to a tab's
    /// main screen, inside its NavigationStack.
    func scrollsToTopOnTabSelection(section: some Hashable = 0) -> some View {
        modifier(ScrollsToTopOnTabSelection(section: AnyHashable(section)))
    }
}

private struct ScrollsToTopOnTabSelection: ViewModifier {
    let section: AnyHashable
    @Environment(\.workspaceTabSelectionCount) private var selectionCount

    func body(content: Content) -> some View {
        #if os(iOS)
        // SwiftUI's scrollPosition doesn't move a List or Form (checked on
        // the simulator), and ScrollViewReader needs an id on a first row
        // that differs per section; so this finds the list's own scroll view.
        content.background(ScrollToTopTrigger(key: [AnyHashable(selectionCount), section]))
        #else
        content
        #endif
    }
}

#if os(iOS)
import UIKit

/// An invisible view beside a List that, when `key` changes, scrolls the
/// nearest vertical scroll view to its top.
private struct ScrollToTopTrigger: UIViewRepresentable {
    let key: [AnyHashable]

    final class Coordinator {
        var lastKey: [AnyHashable]?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isHidden = true
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        defer { context.coordinator.lastKey = key }
        // Not on first appearance: only on a later change.
        guard let last = context.coordinator.lastKey, last != key else { return }
        // After this update lays out the newly selected content.
        DispatchQueue.main.async {
            guard let scrollView = Self.nearestVerticalScrollView(to: view) else { return }
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: -scrollView.adjustedContentInset.top), animated: false)
        }
    }

    /// The closest scroll view that scrolls vertically, searching outward
    /// from `view` one ancestor at a time, so it's this screen's list and
    /// not another tab's (or the horizontal filter chips).
    private static func nearestVerticalScrollView(to view: UIView) -> UIScrollView? {
        var ancestor = view.superview
        while let current = ancestor {
            if let found = firstVerticalScrollView(in: current, excluding: view) { return found }
            ancestor = current.superview
        }
        return nil
    }

    private static func firstVerticalScrollView(in root: UIView, excluding: UIView) -> UIScrollView? {
        var queue = root.subviews
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if next === excluding || next.isHidden { continue }
            if let scrollView = next as? UIScrollView,
               scrollView.bounds.height > 120,
               scrollView.contentSize.width <= scrollView.bounds.width + 1 {
                return scrollView
            }
            queue.append(contentsOf: next.subviews)
        }
        return nil
    }
}
#endif
