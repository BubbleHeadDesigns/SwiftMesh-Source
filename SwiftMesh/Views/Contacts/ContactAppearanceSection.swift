//
//  ContactAppearanceSection.swift
//  SwiftMesh
//
//  The contact page's Appearance section: a photo or color for this node.
//  Local-only (see NodeAvatar); nothing here is sent to the node or mesh.
//

import SwiftUI
import SwiftData
import PhotosUI
import ImageIO

struct ContactAppearanceSection: View {
    @Bindable var contact: PersistedContact
    @Environment(\.modelContext) private var modelContext
    @State private var photoItem: PhotosPickerItem?
    @State private var customColor: Color = .gray

    var body: some View {
        Section {
            HStack(spacing: 16) {
                NodeAvatar(contact: contact, size: 56)
                VStack(alignment: .leading, spacing: 8) {
                    let hasPhoto = contact.avatarImageData != nil
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label(!hasPhoto ? "Choose Photo" : "Change Photo", systemImage: "photo")
                    }
                    if contact.avatarImageData != nil || contact.avatarColorHex != nil {
                        Button("Use Type Color", systemImage: "arrow.uturn.backward") {
                            contact.avatarImageData = nil
                            contact.avatarColorHex = nil
                            try? modelContext.save()
                        }
                    }
                }
                .buttonStyle(.borderless)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                ForEach(NodeColorPalette.shades, id: \.hex) { shade in
                    let isSelected = contact.avatarColorHex == shade.hex && contact.avatarImageData == nil
                    Button {
                        setColor(shade.hex)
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
                get: { customColor },
                set: { color in
                    customColor = color
                    if let hex = color.hexRGB { setColor(hex) }
                }
            ), supportsOpacity: false)
        } header: {
            Text("Appearance")
        } footer: {
            Text("Only on this device. A photo replaces the color.")
        }
        .onAppear {
            if let hex = contact.avatarColorHex, let color = Color(hexRGB: hex) { customColor = color }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let thumbnail = Self.avatarJPEG(from: data) {
                    contact.avatarImageData = thumbnail
                    try? modelContext.save()
                }
                photoItem = nil
            }
        }
    }

    private func setColor(_ hex: String) {
        contact.avatarColorHex = hex
        contact.avatarImageData = nil
        try? modelContext.save()
    }

    /// A small square-ish JPEG: avatars draw at most ~56 pt, so 256 px is
    /// plenty and keeps backups small.
    static func avatarJPEG(from data: Data, maxPixelSize: Int = 256) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
