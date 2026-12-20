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

    init(fileName: String, maxFileSizeKey: String = MeshLogStorage.maxFileSizeMBKey) {
        self.maxFileSizeKey = maxFileSizeKey

        let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let folder = applicationSupport.appendingPathComponent("SwiftMeshLogs", isDirectory: true)
        fileURL = folder.appendingPathComponent(fileName)
    }

    func loadLines(limit: Int? = nil) -> [String] {
        Self.ioQueue.sync {
            guard let data = try? Data(contentsOf: fileURL),
                  var text = String(data: data, encoding: .utf8) else {
                return []
            }

            while text.hasSuffix("\n") { text.removeLast() }
            let lines = text.split(whereSeparator: { $0.isNewline })
                .map(String.init)

            guard let limit, lines.count > limit else {
                return lines
            }
            return Array(lines.suffix(limit))
        }
    }

    func append(_ line: String) {
        guard !line.isEmpty else { return }
        guard let data = (line + "\n").data(using: .utf8) else { return }

        Self.ioQueue.async { [self] in
            try? fileManager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let handle = try? FileHandle(forWritingTo: fileURL) else {
                fileManager.createFile(atPath: fileURL.path, contents: data)
                return
            }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            trimIfNeededOnQueue()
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

        guard let data = try? Data(contentsOf: fileURL),
              let raw = String(data: data, encoding: .utf8) else { return }
        let lines = raw.split(whereSeparator: { $0.isNewline })
            .map(String.init)

        // Trim to 70% of the cap, not to the cap itself. Trimming to the cap
        // left zero headroom, so once the file was full every subsequent
        // append (several a second on a busy mesh) re-read, split and
        // atomically rewrote the whole file: tens of MB of I/O per second.
        var kept: [String] = []
        var byteBudget = maxBytes * 7 / 10
        for line in lines.reversed() {
            let candidate = line + "\n"
            let candidateBytes = candidate.utf8.count
            if candidateBytes <= byteBudget {
                kept.append(line)
                byteBudget -= candidateBytes
            } else {
                break
            }
            if byteBudget <= 0 { break }
        }

        let trimmed = kept.reversed().joined(separator: "\n")
        let finalText = trimmed.isEmpty ? "" : (trimmed + "\n")
        if let data = finalText.data(using: .utf8) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private func configuredMaxBytes() -> Int {
        let configured = UserDefaults.standard.object(forKey: maxFileSizeKey) as? Int
        let mb = configured ?? MeshLogStorage.defaultMaxFileSizeMB
        return max(1, mb) * 1024 * 1024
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
                let url = folder.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: url),
                      let text = String(data: data, encoding: .utf8) else {
                    return []
                }
                return text.split(whereSeparator: { $0.isNewline })
                    .suffix(limitPerFile)
                    .map(String.init)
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
