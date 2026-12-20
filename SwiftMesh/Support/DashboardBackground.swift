//
//  DashboardBackground.swift
//  SwiftMesh
//
//  Settings › Appearance › Dashboard Background: none (the standard grouped
//  background), a solid color, a two-color gradient, or a photo. With any
//  of them, the Dashboard's cards turn translucent so it shows through.
//  The photo is stored as a downsampled JPEG in Application Support.
//

import SwiftUI
import ImageIO

enum DashboardBackgroundStyle: String, CaseIterable, Identifiable {
    case none, solid, gradient, photo

    var id: String { rawValue }
    var title: LocalizedStringResource {
        switch self {
        case .none: "Standard"
        case .solid: "Solid Color"
        case .gradient: "Gradient"
        case .photo: "Photo"
        }
    }
}

enum DashboardBackgroundSettings {
    static let styleKey = "dashboardBackgroundStyle"
    static let primaryColorKey = "dashboardBackgroundColor"
    static let secondaryColorKey = "dashboardBackgroundColor2"
    static let defaultPrimaryHex = "0E3A5B"
    static let defaultSecondaryHex = "12A594"

    static var photoURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DashboardBackground.jpg")
    }

    /// Saves a picked photo, downsampled to at most `maxPixelSize` on its
    /// long edge (a background never needs full camera resolution).
    @discardableResult
    static func savePhoto(_ data: Data, maxPixelSize: Int = 1800) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return false }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return false }
        try? FileManager.default.createDirectory(at: photoURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? (output as Data).write(to: photoURL, options: .atomic)) != nil
    }
}

extension EnvironmentValues {
    /// True while the Dashboard has a custom background, so its cards use
    /// a translucent material instead of the opaque grouped fill.
    @Entry var dashboardCardsTranslucent = false
}

/// Draws the chosen background, full-bleed, behind the Dashboard.
struct DashboardBackgroundView: View {
    @AppStorage(DashboardBackgroundSettings.styleKey) private var styleRaw = DashboardBackgroundStyle.none.rawValue
    @AppStorage(DashboardBackgroundSettings.primaryColorKey) private var primaryHex = DashboardBackgroundSettings.defaultPrimaryHex
    @AppStorage(DashboardBackgroundSettings.secondaryColorKey) private var secondaryHex = DashboardBackgroundSettings.defaultSecondaryHex
    /// Bumped by the settings screen after a new photo is saved.
    @AppStorage("dashboardBackgroundPhotoVersion") private var photoVersion = 0
    @State private var photo: PlatformImage?

    var body: some View {
        Group {
            switch DashboardBackgroundStyle(rawValue: styleRaw) ?? .none {
            case .none:
                Color.clear
            case .solid:
                Color(hexRGB: primaryHex) ?? .blue
            case .gradient:
                LinearGradient(colors: [Color(hexRGB: primaryHex) ?? .blue, Color(hexRGB: secondaryHex) ?? .teal],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            case .photo:
                if let photo {
                    #if canImport(UIKit)
                    Image(uiImage: photo).resizable().scaledToFill()
                    #else
                    Image(nsImage: photo).resizable().scaledToFill()
                    #endif
                } else {
                    Color.clear
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task(id: "\(styleRaw)-\(photoVersion)") {
            guard styleRaw == DashboardBackgroundStyle.photo.rawValue else { photo = nil; return }
            photo = (try? Data(contentsOf: DashboardBackgroundSettings.photoURL)).flatMap(PlatformImage.init(data:))
        }
    }
}
