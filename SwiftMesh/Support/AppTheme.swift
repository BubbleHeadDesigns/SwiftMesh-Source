//
//  AppTheme.swift
//  SwiftMesh
//
//  The app-wide look: the accent colour picked in Settings › Appearance
//  (Mesh teal, from the app icon, by default) and the tinted backdrop
//  behind each tab's main screen, a wash of that accent at the top fading
//  into the standard grouped background.
//

import SwiftUI

enum AppAccent: String, CaseIterable, Identifiable {
    case mesh, blue, green, orange, purple, red, teal

    static let storageKey = "accentColorName"
    static let defaultName = AppAccent.mesh.rawValue

    var id: String { rawValue }

    init(name: String) {
        self = AppAccent(rawValue: name) ?? .mesh
    }

    var color: Color {
        switch self {
        // The teal-green of the app icon's mesh.
        case .mesh: Color(red: 0.05, green: 0.62, blue: 0.56)
        case .blue: .blue
        case .green: .green
        case .orange: .orange
        case .purple: .purple
        case .red: .red
        case .teal: .teal
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .mesh: "Mesh"
        case .blue: "Blue"
        case .green: "Green"
        case .orange: "Orange"
        case .purple: "Purple"
        case .red: "Red"
        case .teal: "Teal"
        }
    }
}

/// The accent wash behind a tab's main screen.
struct MeshScreenBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            #if os(iOS)
            Color(uiColor: .systemGroupedBackground)
            #else
            Color(nsColor: .windowBackgroundColor)
            #endif
            LinearGradient(
                stops: [
                    .init(color: Color.accentColor.opacity(colorScheme == .dark ? 0.45 : 0.32), location: 0),
                    .init(color: Color.accentColor.opacity(colorScheme == .dark ? 0.16 : 0.12), location: 0.35),
                    .init(color: Color.accentColor.opacity(0.04), location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

extension View {
    /// Puts the accent wash behind this List or Form. Apply it to a tab's
    /// root list itself, inside its NavigationStack, so screens pushed from
    /// it keep the standard background.
    /// On the Mac lists keep the standard window background: a coloured
    /// wash behind a sidebar-style column read as an iPhone screen.
    @ViewBuilder
    func meshScreenBackground() -> some View {
        #if os(macOS)
        self
        #else
        scrollContentBackground(.hidden)
            .background { MeshScreenBackground() }
        #endif
    }
}

extension View {
    /// Keeps a Form or List's rows at most `maxWidth` wide, centred, when
    /// the screen is much wider (iPad, the unfolded iPhone Duo with its
    /// sidebar hidden); a settings row stretched across 1,000 pt put each
    /// label far from its value.
    func readableContentWidth(_ maxWidth: CGFloat = 720) -> some View {
        modifier(ReadableContentWidth(maxWidth: maxWidth))
    }
}

private struct ReadableContentWidth: ViewModifier {
    let maxWidth: CGFloat
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        Group {
            if width > maxWidth + 40 {
                content.contentMargins(.horizontal, (width - maxWidth) / 2, for: .scrollContent)
            } else {
                content
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
