//
//  WatchCache.swift
//  SwiftMeshWatch
//
//  The last chat list and recent messages per thread, kept on the watch so
//  it still shows something useful when the phone is out of range. Plain
//  JSON files in the watch app's Caches directory: the system may purge
//  them, which only costs a blank screen until the phone is back.
//

import Foundation

enum WatchCache {
    /// Threads with cached messages beyond this are dropped, oldest first.
    private static let maxThreads = 20

    private static var directory: URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("WatchCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func saveChats(_ chats: [WatchChatSummary]) {
        write(chats, to: "chats.json")
    }

    static func loadChats() -> [WatchChatSummary] {
        read([WatchChatSummary].self, from: "chats.json") ?? []
    }

    static func saveMessages(_ messages: [WatchMessage], threadKey: String) {
        var all = read([String: [WatchMessage]].self, from: "messages.json") ?? [:]
        all[threadKey] = messages
        if all.count > maxThreads {
            // Keep the threads with the most recent activity.
            let keep = all.sorted { ($0.value.last?.timestamp ?? .distantPast) > ($1.value.last?.timestamp ?? .distantPast) }
                .prefix(maxThreads)
            all = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        write(all, to: "messages.json")
    }

    static func loadMessages(threadKey: String) -> [WatchMessage] {
        read([String: [WatchMessage]].self, from: "messages.json")?[threadKey] ?? []
    }

    private static func write<T: Encodable>(_ value: T, to name: String) {
        guard let dir = directory, let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: dir.appendingPathComponent(name), options: .atomic)
    }

    private static func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let dir = directory, let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
