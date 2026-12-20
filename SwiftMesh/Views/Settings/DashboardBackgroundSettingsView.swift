//
//  DashboardBackgroundSettingsView.swift
//  SwiftMesh
//
//  Settings › Appearance › Dashboard Background. See DashboardBackground.
//

import SwiftUI
import PhotosUI

struct DashboardBackgroundSettingsView: View {
    @AppStorage(DashboardBackgroundSettings.styleKey) private var styleRaw = DashboardBackgroundStyle.none.rawValue
    @AppStorage(DashboardBackgroundSettings.primaryColorKey) private var primaryHex = DashboardBackgroundSettings.defaultPrimaryHex
    @AppStorage(DashboardBackgroundSettings.secondaryColorKey) private var secondaryHex = DashboardBackgroundSettings.defaultSecondaryHex
    @AppStorage("dashboardBackgroundPhotoVersion") private var photoVersion = 0
    @State private var photoItem: PhotosPickerItem?
    @State private var photoError: String?

    private var style: DashboardBackgroundStyle { DashboardBackgroundStyle(rawValue: styleRaw) ?? .none }

    var body: some View {
        Form {
            Section {
                Picker("Background", selection: $styleRaw) {
                    ForEach(DashboardBackgroundStyle.allCases) { Text($0.title).tag($0.rawValue) }
                }
            } footer: {
                Text("Shown behind the Dashboard, with its cards made translucent so it shows through.")
            }
            if style == .solid || style == .gradient {
                Section(style == .gradient ? "Colors" : "Color") {
                    ColorPicker(style == .gradient ? "Top" : "Color", selection: colorBinding($primaryHex, fallback: .blue), supportsOpacity: false)
                    if style == .gradient {
                        ColorPicker("Bottom", selection: colorBinding($secondaryHex, fallback: .teal), supportsOpacity: false)
                    }
                }
            }
            if style == .photo {
                Section {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label(FileManager.default.fileExists(atPath: DashboardBackgroundSettings.photoURL.path) ? "Change Photo" : "Choose Photo",
                              systemImage: "photo")
                    }
                    if let photoError {
                        Text(photoError).foregroundStyle(Color.accessibleError)
                    }
                }
            }
            if style != .none {
                Section("Preview") {
                    ZStack {
                        DashboardBackgroundView()
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(.regularMaterial)
                            .frame(width: 160, height: 90)
                            .overlay { Text("Card").font(.headline) }
                    }
                    .frame(height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .listRowInsets(EdgeInsets())
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Dashboard Background")
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), DashboardBackgroundSettings.savePhoto(data) {
                    photoVersion += 1
                    photoError = nil
                } else {
                    photoError = String(localized: "Couldn't use that photo.")
                }
                photoItem = nil
            }
        }
    }

    private func colorBinding(_ hex: Binding<String>, fallback: Color) -> Binding<Color> {
        Binding(
            get: { Color(hexRGB: hex.wrappedValue) ?? fallback },
            set: { if let value = $0.hexRGB { hex.wrappedValue = value } }
        )
    }
}
