//
//  GlassBackground.swift
//  SwiftMesh
//
//  Liquid Glass for the app's own floating controls (map buttons and
//  legends, toasts) on iOS and macOS 26 and later. Standard controls get it
//  from the system; these are custom views, so they opt in here. Earlier
//  systems keep the material background they had before.
//

import SwiftUI

extension View {
    /// Liquid Glass in `shape` where available, otherwise `fallback`.
    /// `interactive` makes the glass react to touches, for buttons.
    @ViewBuilder
    func glassBackground<S: Shape>(
        in shape: S,
        interactive: Bool = false,
        fallback: Material = .regularMaterial
    ) -> some View {
        if #available(iOS 26, macOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(fallback, in: shape)
        }
    }
}

extension View {
    /// A custom bar (status strip, group picker, selection actions) along
    /// `edge`. On iOS and macOS 26 and later it floats: content scrolls
    /// beneath it under the system's scroll edge effect, as it does under
    /// the navigation and tab bars. Earlier systems get the inset on a
    /// solid bar background they had before.
    @ViewBuilder
    func floatingBar<Bar: View>(edge: VerticalEdge, @ViewBuilder bar: () -> Bar) -> some View {
        if #available(iOS 26, macOS 26, *) {
            safeAreaBar(edge: edge, spacing: 0) { bar() }
        } else {
            safeAreaInset(edge: edge, spacing: 0) { bar().background(.bar) }
        }
    }
}

extension View {
    /// Keeps the navigation bar, and with it the screen's title, on screen
    /// while scrolling. iOS 27 minimizes it on scroll by default, which hid
    /// the title (seen on Diagnostics, where the section picker slid up
    /// into its place).
    @ViewBuilder
    func keepsNavigationBarVisible() -> some View {
        #if os(iOS)
        if #available(iOS 27, *) {
            toolbarMinimizationBehavior(.never, for: .navigationBar)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
