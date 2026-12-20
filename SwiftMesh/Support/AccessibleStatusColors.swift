//
//  AccessibleStatusColors.swift
//  SwiftMesh
//
//  Small-text status/error colors tuned to meet WCAG 2.1 AA (4.5:1) against
//  the plain system background in both appearances. Plain `Color.red` /
//  `Color.green` are vivid enough for icons and large text (they clear the
//  3:1 UI-component threshold) but fall short for the caption-sized status
//  and validation text this app pairs them with — confirmed by computing
//  contrast against systemBackground: systemRed on white is ~3.55:1,
//  systemGreen on white is ~2.22:1, systemOrange on white is ~2.20:1, all
//  below the 4.5:1 normal-text minimum. These use accessible Material-
//  palette shades instead, picked separately per appearance since a single
//  static color can't satisfy 4.5:1 against both a near-white and a
//  near-black background. Vivid orange in particular can't be darkened to
//  4.5:1 while staying hue-pure (high red channel keeps luminance up), so
//  its light-mode value reads more "burnt orange" than the vivid system
//  orange used for icons/badges — same tradeoff most design systems make
//  for warning text specifically.
//

import SwiftUI

extension Color {
    /// Use for small error/validation text where plain `.red` would fail
    /// contrast (icons and large/bold text can keep using `.red`).
    static let accessibleError = Color(
        light: PlatformColor(red: 0.718, green: 0.110, blue: 0.110, alpha: 1), // Material Red 800, ~6.6:1 on white
        dark: PlatformColor(red: 1.0, green: 0.541, blue: 0.502, alpha: 1)     // Material Red A100, ~9.2:1 on black
    )

    /// Use for small success/status text where plain `.green` would fail
    /// contrast (icons and large/bold text can keep using `.green`).
    static let accessibleSuccess = Color(
        light: PlatformColor(red: 0.106, green: 0.369, blue: 0.125, alpha: 1), // Material Green 800, ~7.9:1 on white
        dark: PlatformColor(red: 0.506, green: 0.780, blue: 0.518, alpha: 1)   // Material Green 300, ~10.4:1 on black
    )

    /// Use for small warning text where plain `.orange` would fail contrast
    /// (icons and large/bold text can keep using `.orange`).
    static let accessibleWarning = Color(
        light: PlatformColor(red: 0.749, green: 0.212, blue: 0.047, alpha: 1), // Material Deep Orange 900, ~5.6:1 on white
        dark: PlatformColor(red: 1.0, green: 0.8, blue: 0.502, alpha: 1)       // Material Orange 200, ~14.2:1 on black
    )

    /// Resolves to a different concrete color per appearance at draw time —
    /// the same effect as an asset-catalog "Any/Dark" color pair, just
    /// defined in code so an audit can point at the exact RGB values used.
    fileprivate init(light: PlatformColor, dark: PlatformColor) {
        #if os(iOS)
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
        #elseif os(macOS)
        // bestMatch also maps the high-contrast and vibrant variants, which
        // a direct name comparison missed (high-contrast dark got the
        // light-mode colors).
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
        #endif
    }
}

#if os(iOS)
private typealias PlatformColor = UIColor
#elseif os(macOS)
private typealias PlatformColor = NSColor
#endif

#if os(macOS)
private extension NSColor {
    convenience init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.init(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}
#endif
