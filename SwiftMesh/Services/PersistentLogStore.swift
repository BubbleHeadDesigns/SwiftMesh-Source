//  PersistentLogStore.swift
//  SwiftMesh
//
//  Lightweight file-backed ring buffers for on-device log files. We keep
//  logs even when SwiftUI state is torn down, then trim by file size so Siri
//  analysis stays possible without surprising disk growth.
//

import Foundation

enum MeshLogStorage {
    static let maxFileSizeMBKey = "meshLogMaxFileSizeMB"
    static let siriAnalysisEnabledKey = "meshLogSiriAnalysisEnabled"
    static let defaultMaxFileSizeMB = 5
    static let allowedMaxFileSizesMB: [Int] = [1, 2, 5, 10, 20, 50]

    enum FileName {
        static let diagnosticsPrefix = "swiftmesh_diagnostics_"
        static let repeaterPrefix = "swiftmesh_repeater_"
    }
}

final class PersistentLogStore: @unchecked Sendable {
    private static let ioQueue = DispatchQueue(label: "dev.swiftmesh.persistent-log-store", qos: .utility)
    private let fileURL: URL
    private let maxFileSizeKey: String
    private let fileManager = FileManager.default

    init(fileName: String, maxFileSizeKey: String = MeshLogStorage.maxFileSizeMBKey,
         directory: URL? = nil) {
        self.maxFileSizeKey = maxFileSizeKey
        fileURL = (directory ?? Self.logFolderURL()).appendingPathComponent(fileName)
    }

    func loadLines(limit: Int? = nil) -> [String] {
        Self.ioQueue.sync { Self.readLines(at: fileURL, limit: limit) }
    }

    /// The writer terminates records with LF. Walk the mapped bytes from
    /// the end so a small tail request decodes only complete recent lines.
    private static func readLines(at url: URL, limit: Int?) -> [String] {
        if let limit, limit <= 0 { return [] }
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return [] }
        var start = data.startIndex
        if var remaining = limit {
            var hasContent = false
            for index in data.indices.reversed() {
                let byte = data[index]
                if byte == 10 {
                    if hasContent { remaining -= 1 }
                    if remaining == 0 {
                        start = index + 1
                        break
                    }
                    hasContent = false
                } else if byte != 13 {
                    hasContent = true
                }
            }
        }
        guard let text = String(data: data[start...], encoding: .utf8) else { return [] }
        return text.split(whereSeparator: { $0.isNewline }).suffix(limit ?? Int.max).map(String.init)
    }

    func append(_ line: String) {
        guard !line.isEmpty else { return }
        Self.ioQueue.async { [self] in
            let cap = configuredMaxBytes()
            var data = Data((line + "\n").utf8)
            if data.count > cap {
                // A single impossible-to-fit record must not erase older
                // history or the other valid records in its batch.
                var valid = Data()
                for record in data.split(separator: 10) where record.count < cap {
                    valid.append(record)
                    valid.append(10)
                }
                guard !valid.isEmpty else { return }
                data = valid
            }
            try? fileManager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                if fileManager.fileExists(atPath: fileURL.path) {
                    let handle = try FileHandle(forWritingTo: fileURL)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                } else {
                    try data.write(to: fileURL, options: .withoutOverwriting)
                }
                // The first batch can already exceed the configured size.
                trimIfNeededOnQueue()
            } catch {
                // Never replace a pre-existing log after a failed open or seek.
                return
            }
        }
    }

    /// Queues several newline-delimited records as one file operation. This
    /// keeps a busy RX stream from opening, seeking, and closing the log file
    /// once per packet.
    func append(lines: [String]) {
        append(lines.filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    func trimIfNeeded() {
        Self.ioQueue.async { [self] in trimIfNeededOnQueue() }
    }

    private func trimIfNeededOnQueue() {
        let maxBytes = max(1, configuredMaxBytes())

        guard fileManager.fileExists(atPath: fileURL.path) else { return }
        guard let attrs = try? fileManager.attributesOfItem(atPath: fileURL.path),
              let currentBytes = attrs[.size] as? NSNumber,
              currentBytes.intValue > maxBytes else { return }

        guard let data = try? Data(contentsOf: fileURL, options: .alwaysMapped) else { return }
        // Leave headroom for the next burst. Keep a larger newest record
        // intact if it fits the full cap. Never split a UTF-8 character.
        let target = maxBytes * 7 / 10
        let tail = data.suffix(target + 1)
        var boundary = tail.firstIndex(of: 10)
        if boundary == nil || boundary == data.count - 1 {
            let records = data.last == 10 ? data.dropLast() : data[...]
            boundary = records.suffix(maxBytes).lastIndex(of: 10)
        }
        let start = boundary.map { $0 + 1 } ?? data.endIndex
        try? data[start...].write(to: fileURL, options: .atomic)
    }

    private func configuredMaxBytes() -> Int {
        let configured = UserDefaults.standard.object(forKey: maxFileSizeKey) as? Int
        let mb = configured ?? MeshLogStorage.defaultMaxFileSizeMB
        return min(max(1, mb), Int.max / 7 / 1_048_576) * 1_048_576
    }

    static func trimAllKnownLogFiles() {
        let folder = logFolderURL()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        names.forEach {
            PersistentLogStore(fileName: $0).trimIfNeeded()
        }
    }

    static func loadAllKnownLogLines(limitPerFile: Int = 250) -> [String] {
        Self.ioQueue.sync {
            let folder = logFolderURL()
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            // Oldest-written file first, so the tail of the result comes
            // from the log written most recently. Sorting by name put an
            // old repeater log last and made "recent entries" days stale.
            func modified(_ name: String) -> Date {
                let attrs = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
                return (attrs?[.modificationDate] as? Date) ?? .distantPast
            }
            let ordered = names.map { ($0, modified($0)) }.sorted { $0.1 < $1.1 }.map(\.0)
            return ordered.flatMap { name -> [String] in
                readLines(at: folder.appendingPathComponent(name), limit: limitPerFile)
            }
        }
    }

    /// Deletes the persisted diagnostic history. Active in-memory log views
    /// continue receiving new events after this action.
    static func clearAllKnownLogFiles() {
        Self.ioQueue.sync {
            try? FileManager.default.removeItem(at: logFolderURL())
        }
    }

    private static func logFolderURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("SwiftMeshLogs", isDirectory: true)
    }
}

extension PersistentLogStore {
    /// Repeater filenames identify the remote node, not a companion profile.
    static func usage(profile: String, directory: URL? = nil) throws -> (radio: Int64, repeaters: Int64) {
        try ioQueue.sync {
            let folder = directory ?? logFolderURL()
            guard FileManager.default.fileExists(atPath: folder.path) else { return (0, 0) }
            let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
            var radio: Int64 = 0
            var repeaters: Int64 = 0
            for url in files {
                let name = url.lastPathComponent
                let local = name == MeshLogStorage.FileName.diagnosticsPrefix + profile + ".log"
                guard local || (name.hasPrefix(MeshLogStorage.FileName.repeaterPrefix) && name.hasSuffix(".jsonl")) else { continue }
                let values = try url.resourceValues(forKeys: keys)
                guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                let size = Int64(values.fileSize ?? 0)
                if local { radio += size } else { repeaters += size }
            }
            return (radio, repeaters)
        }
    }
}
