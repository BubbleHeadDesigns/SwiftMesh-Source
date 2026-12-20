//
//  NodeColorsView.swift
//  SwiftMesh
//
//  Settings › Appearance › Node Colors: the avatar color for each node
//  type. A node's own color or photo (on its contact page) still wins.
//

import SwiftUI
import MeshCore

struct NodeColorsView: View {
    var body: some View {
        Form {
            NodeTypeColorSection(type: .chat, title: "Companions")
            NodeTypeColorSection(type: .repeater, title: "Repeaters")
            NodeTypeColorSection(type: .room, title: "Room Servers")
        }
        .formStyle(.grouped)
        .navigationTitle("Node Colors")
    }
}

private struct NodeTypeColorSection: View {
    let type: ContactType
    let title: LocalizedStringResource
    @AppStorage private var storedHex: String

    init(type: ContactType, title: LocalizedStringResource) {
        self.type = type
        self.title = title
        _storedHex = AppStorage(wrappedValue: "", NodeTypeColors.storageKey(for: type))
    }

    private var currentColor: Color {
        Color(hexRGB: storedHex) ?? NodeTypeColors.defaultColor(for: type)
    }

    var body: some View {
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                ForEach(NodeColorPalette.shades, id: \.hex) { shade in
                    let isSelected = storedHex == shade.hex
                    Button {
                        storedHex = shade.hex
                    } label: {
                        Circle()
                            .fill(Color(hexRGB: shade.hex) ?? .gray)
                            .frame(width: 30, height: 30)
                            .overlay { if isSelected { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(shade.name))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            ColorPicker("Custom Color", selection: Binding(
                get: { currentColor },
                set: { if let hex = $0.hexRGB { storedHex = hex } }
            ), supportsOpacity: false)
            if !storedHex.isEmpty {
                Button("Use Default Color") { storedHex = "" }
            }
        } header: {
            HStack {
                Circle().fill(currentColor).frame(width: 12, height: 12).accessibilityHidden(true)
                Text(title)
            }
        }
    }
}
