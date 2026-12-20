import Foundation
import SwiftData

/// Track distinct visits so closing one window cannot unprotect another.
@MainActor
enum StorageVisits {
    private static var visits: [UUID: (profile: String, thread: String)] = [:]

    static func open(_ id: UUID, profile: String, thread: String) {
        visits[id] = (profile, thread)
    }

    static func close(_ id: UUID) { visits[id] = nil }

    static func threads(for profile: String) -> Set<String> {
        Set(visits.values.filter { $0.profile == profile }.map(\.thread))
    }
}

struct StorageReview: Sendable {
    enum Category: String, CaseIterable, Identifiable, Sendable {
        case text, images
        var id: Self { self }
        var title: String {
            switch self {
            case .text: String(localized: "Messages without images")
            case .images: String(localized: "Messages with images")
            }
        }
    }

    struct Selection: Equatable, Sendable {
        let profile: String
        let days: Int
        let category: Category
    }

    struct Candidate: Equatable, Sendable {
        let thread: String
        let date: Date
        let bytes: Int64
    }

    enum Failure: LocalizedError {
        case changed, pending
        var errorDescription: String? {
            switch self {
            case .changed: String(localized: "The cleanup selection changed. Refresh and review it again.")
            case .pending: String(localized: "Changes are still being saved. Try again after they finish.")
            }
        }
    }

    let selection: Selection
    let asOf: Date
    let radioName: String
    let logBytes: Int64
    let repeaterBytes: Int64
    let contacts: Int
    let tracks: Int
    let samples: Int
    let telemetry: Int
    private(set) var messages = 0
    private(set) var images = 0
    private(set) var textBytes: Int64 = 0
    private(set) var imageBytes: Int64 = 0
    private(set) var candidates: [UUID: Candidate] = [:]
    var removableBytes: Int64 { candidates.values.reduce(0) { $0 + $1.bytes } }
    var conversations: Int { Set(candidates.values.map(\.thread)).count }

    static func scan(_ selection: Selection, in context: ModelContext, open: Set<String>,
                     now: Date = .now, logDirectory: URL? = nil) throws -> StorageReview {
        let profile = selection.profile
        guard [30, 90, 365].contains(selection.days),
              let radio = try context.fetch(FetchDescriptor<DeviceProfile>(predicate: #Predicate { $0.id == profile })).first
        else { throw Failure.changed }
        let logs = try PersistentLogStore.usage(profile: profile, directory: logDirectory)
        var result = StorageReview(selection: selection, asOf: now, radioName: radio.displayName,
            logBytes: logs.radio, repeaterBytes: logs.repeaters,
            contacts: try context.fetchCount(FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.deviceProfileID == profile })),
            tracks: try context.fetchCount(FetchDescriptor<LocationTrackPoint>(predicate: #Predicate { $0.deviceProfileID == profile })),
            samples: try context.fetchCount(FetchDescriptor<HeatmapSample>(predicate: #Predicate { $0.deviceProfileID == profile })),
            telemetry: try context.fetchCount(FetchDescriptor<TelemetrySample>(predicate: #Predicate { $0.deviceProfileID == profile })))
        let cutoff = now.addingTimeInterval(-Double(selection.days) * 86400)
        let activeSince = now.addingTimeInterval(-30 * 86400)
        var protected = open
        let pinned = try context.fetch(FetchDescriptor<ConversationFlag>(predicate: #Predicate {
            $0.deviceProfileID == profile && $0.isPinned
        }))
        protected.formUnion(pinned.map(\.threadID))
        let scheduled = try context.fetch(FetchDescriptor<ScheduledMessage>(predicate: #Predicate { $0.deviceProfileID == profile }))
        protected.formUnion(scheduled.map(\.threadID))
        let drafts = try ChatDraftAddress.savedKeys(for: radio)
        if !drafts.isEmpty {
            let channels = try context.fetch(FetchDescriptor<PersistedChannel>(predicate: #Predicate { $0.deviceProfileID == profile }))
            for channel in channels {
                let thread = "channel:\(channel.index)"
                let identity = channel.secretHex.isEmpty ? "name:" + channel.name : channel.secretHex.lowercased()
                if ChatDraftAddress(profile: profile, thread: thread, channelIdentity: identity).isSaved(in: drafts) {
                    protected.insert(thread)
                }
            }
        }
        var request = FetchDescriptor<PersistedMessage>(predicate: #Predicate { $0.deviceProfileID == profile })
        request.includePendingChanges = false
        let batch = 256
        let rows = try context.fetch(request, batchSize: batch)
        for start in stride(from: 0, to: rows.count, by: batch) {
            try Task.checkCancellation()
            autoreleasepool {
                for index in start..<min(start + batch, rows.count) {
                    let row = rows[index]
                    let text = Int64(row.text.utf8.count)
                    let image = row.imageData
                    let bytes = Int64(image?.count ?? 0)
                    result.messages += 1
                    result.textBytes += text
                    result.imageBytes += bytes
                    if image != nil { result.images += 1 }
                    let thread = row.threadID
                    guard !protected.contains(thread) else { continue }
                    if row.receivedAt >= activeSince || (!row.isOutgoing && !row.isRead && !row.isDeletedLocally)
                        || (row.isOutgoing && [.sending, .sent, .failed].contains(row.deliveryStatus)) {
                        protected.insert(thread)
                        continue
                    }
                    guard row.receivedAt < cutoff, !row.isBookmarked, !row.isKeywordFiltered,
                          !row.isDeletedLocally, (image != nil) == (selection.category == .images) else { continue }
                    result.candidates[row.id] = Candidate(thread: thread, date: row.receivedAt, bytes: text + bytes)
                }
            }
        }
        if !drafts.isEmpty {
            for thread in Set(result.candidates.values.map(\.thread)) {
                if ChatDraftAddress(profile: profile, thread: thread).isSaved(in: drafts) { protected.insert(thread) }
            }
        }
        result.candidates = result.candidates.filter { !protected.contains($0.value.thread) }
        return result
    }

    /// Recheck the exact preview against committed data and open windows.
    /// Use a disposable writer so an error cannot commit or roll back chat edits.
    @MainActor
    func removeReviewed(in container: ModelContainer, save: (ModelContext) throws -> Void = { try $0.save() }) throws {
        guard !container.mainContext.hasChanges else { throw Failure.pending }
        let writer = ModelContext(container)
        writer.autosaveEnabled = false
        let current = try Self.scan(selection, in: writer, open: StorageVisits.threads(for: selection.profile), now: asOf)
        guard !candidates.isEmpty, current.candidates == candidates, current.radioName == radioName else { throw Failure.changed }
        let profile = selection.profile
        let ids = Array(candidates.keys)
        for start in stride(from: 0, to: ids.count, by: 256) {
            let group = Array(ids[start..<min(start + 256, ids.count)])
            let request = FetchDescriptor<PersistedMessage>(predicate: #Predicate {
                $0.deviceProfileID == profile && group.contains($0.id)
            })
            let matches = try writer.fetch(request)
            guard matches.count == group.count else { throw Failure.changed }
            for row in matches { writer.delete(row) }
        }
        try save(writer)
    }
}
