//
//  PlatformIdiom.swift
//  SwiftMesh
//

import SwiftUI

/// Whether the current layout has room for the sidebar-style workspace.
/// macOS always uses it; iOS bases the decision on the size classes currently
/// proposed to this view so the same app can move between compact and expanded
/// displays without assuming a particular device or orientation.
///
/// This same condition also determines whether push-style navigation
/// (`NavigationLink` / `.navigationDestination(item:)`) actually activates:
/// confirmed live, repeatedly, that it does not under `.sidebarAdaptable` —
/// the row's tap correctly updates selection state every time, but the
/// destination never appears. `ContactsListView`, `ContactDetailView`,
/// `ChatsListView`, and `ChatDetailView` all key their sheet-vs-push split
/// off this same value, so a sidebar-style iPad gets the same reliable
/// sheet workaround macOS does instead of a silently-broken push.
/// This also lets an unfolded iPhone Duo use the expanded layout when its
/// inner display provides regular width and height, while its outer display
/// returns to the compact phone navigation.
enum PlatformIdiom {
    static func wantsSidebarStyle(
        horizontalSizeClass: UserInterfaceSizeClass? = nil,
        verticalSizeClass: UserInterfaceSizeClass? = nil
    ) -> Bool {
        #if os(macOS)
        true
        #elseif os(iOS)
        horizontalSizeClass == .regular && verticalSizeClass == .regular
        #else
        false
        #endif
    }
}
