//
//  NodeAppearance.swift
//  SwiftMesh
//
//  How a node is drawn: a per-node photo or color (local-only, on
//  PersistedContact) over a per-type color (Settings › Appearance › Node
//  Colors) over the built-in type color. One `NodeAvatar` view so the
//  contacts list, cards, and node pages all agree.
//

import SwiftUI
import ImageIO
import MeshCore

/// The 12 preset shades offered for node and type colors, as RGB hex.
enum NodeColorPalette {
    static let shades: [(name: LocalizedStringResource, hex: String)] = [
        ("Red", "E5484D"), ("Orange", "F76B15"), ("Amber", "FFB224"), ("Yellow", "F5D90A"),
        ("Lime", "99D52A"), ("Green", "30A46C"), ("Teal", "12A594"), ("Cyan", "05A2C2"),
        ("Blue", "0090FF"), ("Indigo", "3E63DD"), ("Purple", "8E4EC6"), ("Pink", "D6409F"),
    ]
}

extension Color {
    /// "RRGGBB" (with or without "#"). Nil for anything else.
    init?(hexRGB: String) {
        var hex = hexRGB.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    /// "RRGGBB" in sRGB, for storing a ColorPicker choice.
    var hexRGB: String? {
        #if canImport(UIKit)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        #else
        guard let rgb = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        let red = rgb.redComponent, green = rgb.greenComponent, blue = rgb.blueComponent
        #endif
        func byte(_ component: CGFloat) -> Int { Int((min(max(component, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}

/// Per-type colors, stored as hex in UserDefaults. Unset means the
/// built-in default.
enum NodeTypeColors {
    static func storageKey(for type: ContactType) -> String {
        switch type {
        case .chat: "nodeTypeColor.chat"
        case .repeater: "nodeTypeColor.repeater"
        case .room: "nodeTypeColor.room"
        }
    }

    static func defaultColor(for type: ContactType) -> Color {
        switch type {
        case .repeater: .orange
        case .room: .purple
        case .chat: .indigo
        }
    }

    static func color(for type: ContactType, defaults: UserDefaults = .standard) -> Color {
        defaults.string(forKey: storageKey(for: type)).flatMap(Color.init(hexRGB:)) ?? defaultColor(for: type)
    }

    static func color(forTypeRawValue raw: UInt8) -> Color {
        color(for: ContactType(rawValue: raw) ?? .chat)
    }
}

/// A node's avatar: its photo if it has one, otherwise a colored circle
/// with the node-type glyph.
struct NodeAvatar: View {
    let contact: PersistedContact
    var size: CGFloat = 32
    // Read so a type-color change in Settings redraws every avatar.
    @AppStorage("nodeTypeColor.chat") private var chatColorHex = ""
    @AppStorage("nodeTypeColor.repeater") private var repeaterColorHex = ""
    @AppStorage("nodeTypeColor.room") private var roomColorHex = ""

    var body: some View {
        let photo = contact.avatarImageData
        Group {
            if let data = photo, let image = AvatarImageCache.image(for: contact, data: data) {
                #if canImport(UIKit)
                Image(uiImage: image).resizable().scaledToFill()
                #else
                Image(nsImage: image).resizable().scaledToFill()
                #endif
            } else {
                Image(systemName: glyph)
                    .font(.system(size: size * 0.45, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(contact.isBlocked ? AnyShapeStyle(.secondary) : AnyShapeStyle(fill))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .opacity(contact.isBlocked && photo != nil ? 0.5 : 1)
        .accessibilityHidden(true)
    }

    private var glyph: String {
        switch contact.typeRawValue {
        case ContactType.repeater.rawValue: "antenna.radiowaves.left.and.right"
        case ContactType.room.rawValue: "person.3.fill"
        default: "person.fill"
        }
    }

    private var fill: Color {
        if let hex = contact.avatarColorHex, let color = Color(hexRGB: hex) { return color }
        let type = ContactType(rawValue: contact.typeRawValue) ?? .chat
        let stored: String = switch type {
        case .chat: chatColorHex
        case .repeater: repeaterColorHex
        case .room: roomColorHex
        }
        return Color(hexRGB: stored) ?? NodeTypeColors.defaultColor(for: type)
    }
}

/// Avatars decoded once, small. `PlatformImage(data:)` in `NodeAvatar`'s
/// body decoded the full photo on every render of every row that showed
/// it; this keeps a 160 px thumbnail per contact, keyed by the contact's
/// last change so a new photo replaces it.
@MainActor
enum AvatarImageCache {
    private static let cache = NSCache<NSString, PlatformImage>()
    private static let pixelSize = 160

    static func image(for contact: PersistedContact, data: Data) -> PlatformImage? {
        let key = "\(contact.id)|\(contact.lastModified.timeIntervalSinceReferenceDate)|\(data.count)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: pixelSize,
              ] as CFDictionary)
        else { return nil }
        #if canImport(UIKit)
        let image = UIImage(cgImage: cgImage)
        #else
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #endif
        cache.setObject(image, forKey: key)
        return image
    }
}

/// A sender with no contact to draw (a channel post's claimed "Name:", a
/// room author): their initials on a color picked from the name, so the
/// same name always gets the same color.
struct InitialsAvatar: View {
    let name: String
    var size: CGFloat = 28

    var body: some View {
        Text(Self.initials(for: name))
            .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Self.color(for: name), in: Circle())
            .accessibilityHidden(true)
    }

    /// Up to two letters: first letters of the first two words, or the
    /// first two characters of a single word ("KF4VE" → "KF").
    static func initials(for name: String) -> String {
        // Brackets and other punctuation aren't initials: "Maya (Capitol
        // Hill)" was "M(". Emoji and other symbols are kept.
        let name = String(name.filter { !$0.isPunctuation || $0 == "-" || $0 == "_" })
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" }).filter { !$0.isEmpty }
        let letters: String
        if words.count >= 2 {
            letters = String(words[0].prefix(1)) + String(words[1].prefix(1))
        } else {
            letters = String((words.first ?? Substring(name)).prefix(2))
        }
        return letters.uppercased()
    }

    /// Stable across launches (unlike `hashValue`): a simple sum of the
    /// name's bytes picks one of the palette shades.
    static func color(for name: String) -> Color {
        let shades = NodeColorPalette.shades
        let index = name.lowercased().utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0x7FFF_FFFF } % shades.count
        return Color(hexRGB: shades[index].hex) ?? .gray
    }
}

/// Who to draw next to a message in a group thread.
enum MessageAvatar {
    case contact(PersistedContact)
    case initials(String)
}
