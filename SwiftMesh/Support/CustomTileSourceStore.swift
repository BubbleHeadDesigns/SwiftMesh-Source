//
//  CustomTileSourceStore.swift
//  SwiftMesh
//
//  User-added basemap tile sources (Map Options > Basemap > Add Custom
//  Tile Source…) — a named XYZ tile URL template the user supplies
//  themselves, validated to HTTPS and the standard {z}/{x}/{y} MapKit
//  placeholder syntax. Small, user-editable list, so UserDefaults JSON
//  is enough — same pattern as CannedMessageStore, not a SwiftData table.
//

import Foundation
import Observation

struct CustomTileSource: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var urlTemplate: String

    init(id: UUID = UUID(), name: String, urlTemplate: String) {
        self.id = id
        self.name = name
        self.urlTemplate = urlTemplate
    }
}

@MainActor
@Observable
final class CustomTileSourceStore {
    static let shared = CustomTileSourceStore()

    private static let key = "customTileSources"

    var sources: [CustomTileSource] {
        didSet { save() }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode([CustomTileSource].self, from: data) {
            sources = decoded
        } else {
            sources = []
        }
    }

    /// HTTPS only (a tile source fetches hundreds of requests per session,
    /// not something to send over plaintext), and must carry all three
    /// MapKit placeholders — a URL missing one would just fetch the same
    /// tile for every zoom/position instead of failing loudly.
    enum ValidationError: LocalizedError {
        case emptyName
        case notHTTPS
        case missingPlaceholders
        case unsupportedPlaceholder
        case invalidURL

        var errorDescription: String? {
            switch self {
            case .emptyName: "Give this tile source a name."
            case .notHTTPS: "The URL must start with https://."
            case .missingPlaceholders: "The URL must contain {z}, {x}, and {y} placeholders."
            case .unsupportedPlaceholder: "Only {z}, {x}, and {y} are supported. Replace {s} or other placeholders with a fixed value (for example, a instead of {s})."
            case .invalidURL: "That isn't a valid URL. Check for spaces and make sure it includes a host name."
            }
        }
    }

    static func validate(name: String, urlTemplate: String) -> ValidationError? {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .emptyName }
        guard urlTemplate.lowercased().hasPrefix("https://") else { return .notHTTPS }
        guard urlTemplate.contains("{z}"), urlTemplate.contains("{x}"), urlTemplate.contains("{y}") else {
            return .missingPlaceholders
        }
        // MapKit substitutes only {x}, {y}, {z} (and {scale}); anything
        // else, like a {s} subdomain, would be fetched literally and fail
        // silently.
        let substituted = urlTemplate
            .replacingOccurrences(of: "{z}", with: "1")
            .replacingOccurrences(of: "{x}", with: "1")
            .replacingOccurrences(of: "{y}", with: "1")
            .replacingOccurrences(of: "{scale}", with: "1")
        guard !substituted.contains("{"), !substituted.contains("}") else { return .unsupportedPlaceholder }
        guard !substituted.contains(where: \.isWhitespace),
              let url = URL(string: substituted),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty
        else { return .invalidURL }
        return nil
    }

    @discardableResult
    func add(name: String, urlTemplate: String) -> ValidationError? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if let error = Self.validate(name: trimmedName, urlTemplate: trimmedURL) { return error }
        sources.append(CustomTileSource(name: trimmedName, urlTemplate: trimmedURL))
        return nil
    }

    func remove(at offsets: IndexSet) {
        sources.remove(atOffsets: offsets)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(sources) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}
