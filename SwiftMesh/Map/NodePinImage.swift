//
//  NodePinImage.swift
//  SwiftMesh
//
//  The map's node markers: a round badge in the node's own color (or its
//  photo) with its type glyph, ringed in the signal-quality color, white
//  border and a soft shadow. Rendered once per distinct look with
//  SwiftUI's ImageRenderer and cached, because a busy mesh plots 1,000+
//  markers and a live SwiftUI view per marker would be far too heavy.
//

import SwiftUI
import MapKit
import MeshCore

@MainActor
enum NodePinImage {
    static let size: CGFloat = 44
    private static var cache: [String: PlatformImage] = [:]

    /// `ring` is the signal-quality color; nil draws no ring (heard-only
    /// nodes, which have no signal history).
    static func image(typeRawValue: UInt8, fill: Color, ring: Color?, photo: Data?, dimmed: Bool, cacheKey: String) -> PlatformImage? {
        if let cached = cache[cacheKey] { return cached }
        let view = Pin(glyph: glyph(for: typeRawValue), fill: fill, ring: ring,
                       photo: photo.flatMap(PlatformImage.init(data:)), dimmed: dimmed)
        let renderer = ImageRenderer(content: view)
        // 3x covers every current screen; a tiny image either way.
        renderer.scale = 3
        #if canImport(UIKit)
        let image = renderer.uiImage
        #else
        let image = renderer.nsImage
        #endif
        if let image {
            if cache.count > 400 { cache.removeAll() }
            cache[cacheKey] = image
        }
        return image
    }

    static func glyph(for typeRawValue: UInt8) -> String {
        switch typeRawValue {
        case ContactType.repeater.rawValue: "antenna.radiowaves.left.and.right"
        case ContactType.room.rawValue: "person.3.fill"
        case 4: "sensor.fill"
        default: "person.fill"
        }
    }

    private struct Pin: View {
        let glyph: String
        let fill: Color
        let ring: Color?
        let photo: PlatformImage?
        let dimmed: Bool

        var body: some View {
            ZStack {
                Circle().fill(.white)
                Group {
                    if let photo {
                        #if canImport(UIKit)
                        Image(uiImage: photo).resizable().scaledToFill()
                        #else
                        Image(nsImage: photo).resizable().scaledToFill()
                        #endif
                    } else {
                        ZStack {
                            // Lighter at the top, like a lit bead, so pins
                            // stand out from the map's own colours.
                            LinearGradient(colors: [fill.mix(with: .white, by: 0.3), fill], startPoint: .top, endPoint: .bottom)
                            Image(systemName: glyph)
                                // The three-person room glyph is much wider.
                                .font(.system(size: glyph == "person.3.fill" ? 12 : 18, weight: .heavy))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .clipShape(Circle())
                .padding(ring == nil ? 3 : 6)
                if let ring {
                    Circle().strokeBorder(ring, lineWidth: 3.5).padding(1.5)
                }
            }
            .frame(width: NodePinImage.size, height: NodePinImage.size)
            .opacity(dimmed ? 0.75 : 1)
            .shadow(color: fill.opacity(dimmed ? 0 : 0.6), radius: 5)
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            .padding(6) // room for the glow
        }
    }
}
