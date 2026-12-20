//
//  CannedMessageStore.swift
//  SwiftMesh
//
//  A user-editable list of quick-pick messages offered in the chat
//  composer — distinct from the OS notification's own Quick Reply action,
//  which only appears on a lock-screen notification. A short canned
//  message ("On my way", "Low battery, going dark") can be sent with one
//  tap from inside the app instead of typing it out each time.
//

import Foundation
import Observation

@MainActor
@Observable
final class CannedMessageStore {
    static let shared = CannedMessageStore()

    private static let key = "cannedMessages"
    private static let defaultMessages = [
        "On my way",
        "Copy that",
        "Standing by",
        "Low battery, going dark soon"
    ]

    var messages: [String] {
        didSet { save() }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            messages = decoded
        } else {
            messages = Self.defaultMessages
        }
    }

    func add(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !messages.contains(trimmed) else { return }
        messages.append(trimmed)
    }

    func remove(at offsets: IndexSet) {
        messages.remove(atOffsets: offsets)
    }

    func move(from source: IndexSet, to destination: Int) {
        messages.move(fromOffsets: source, toOffset: destination)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(messages) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}
