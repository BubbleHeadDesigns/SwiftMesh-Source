//
//  SettingsIcons.swift
//  SwiftMesh
//
//  iOS Settings-style icon tiles: a white symbol on a colored rounded
//  square, used in form section headers and on rows that open a screen.
//  `Section("Radio", symbol:tint:)` keeps each call site a one-line change
//  from a plain `Section("Radio")`.
//

import SwiftUI

struct SettingsIconTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [tint.opacity(0.85), tint], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

/// A form section header: tile plus title.
struct SettingsSectionHeader: View {
    // LocalizedStringResource (Sendable), not LocalizedStringKey: Section's
    // header closure is sent across isolation in Swift 6.
    let title: LocalizedStringResource
    let symbol: String
    let tint: Color

    var body: some View {
        Label {
            Text(title)
        } icon: {
            SettingsIconTile(symbol: symbol, tint: tint, size: 20)
        }
    }
}

/// A row that opens another screen: tile plus title, like iOS Settings.
struct SettingsRowLabel: View {
    let title: LocalizedStringKey
    let symbol: String
    let tint: Color

    init(_ title: LocalizedStringKey, symbol: String, tint: Color) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            SettingsIconTile(symbol: symbol, tint: tint, size: 28)
        }
    }
}

extension Section where Parent == SettingsSectionHeader, Footer == EmptyView, Content: View {
    init(_ title: LocalizedStringResource, symbol: String, tint: Color, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { SettingsSectionHeader(title: title, symbol: symbol, tint: tint) })
    }
}

/// A Settings row that opens another screen. On iPhone and iPad it pushes,
/// like iOS Settings. In the Mac Settings window it opens a sheet instead:
/// a pushed screen's back button landed in the window's tab bar, where it
/// did nothing, and Mac settings windows present detail in sheets anyway.
struct SettingsDestinationLink<Label: View, Destination: View>: View {
    @ViewBuilder let destination: () -> Destination
    @ViewBuilder let label: () -> Label
    #if os(macOS)
    @State private var isPresented = false
    #endif

    init(@ViewBuilder destination: @escaping () -> Destination, @ViewBuilder label: @escaping () -> Label) {
        self.destination = destination
        self.label = label
    }

    var body: some View {
        #if os(macOS)
        Button {
            isPresented = true
        } label: {
            HStack {
                label()
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $isPresented) {
            NavigationStack {
                destination()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { isPresented = false }
                        }
                    }
            }
            .frame(minWidth: 560, idealWidth: 620, minHeight: 520, idealHeight: 620)
        }
        #else
        NavigationLink(destination: destination, label: label)
        #endif
    }
}

extension SettingsDestinationLink where Label == Text {
    init(_ title: LocalizedStringKey, @ViewBuilder destination: @escaping () -> Destination) {
        self.init(destination: destination) { Text(title) }
    }
}
