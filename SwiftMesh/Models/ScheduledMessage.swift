//
//  ScheduledMessage.swift
//  SwiftMesh
//
//  A composed message queued to send at a future time (Chat Composer >
//  Schedule Send). Stored on this device only; sending happens later, from
//  MessagingCenter's own scheduled-send check (see its attach()), only
//  while the app is running and the target device is connected — there is
//  no server or background-execution mechanism to fire it otherwise.
//  `threadID` reuses ChatThread's own "channel:<index>" / "direct:<hex>" /
//  "room:<hex>" format so the firing check can resolve the right send call
//  without a second, parallel target representation.
//

import Foundation
import SwiftData

@Model
public final class ScheduledMessage {
    @Attribute(.unique) public var id: UUID
    public var deviceProfileID: String
    public var threadID: String
    public var text: String
    public var scheduledAt: Date
    var channelFingerprint: Data?
    // A restored archive is historical evidence, not permission to replay a send.
    var restoredForReview: Bool = false
    public var createdAt: Date

    public init(
        id: UUID = UUID(), deviceProfileID: String, threadID: String,
        text: String, scheduledAt: Date, createdAt: Date = .now
    ) {
        self.id = id
        self.deviceProfileID = deviceProfileID
        self.threadID = threadID
        self.text = text
        self.scheduledAt = scheduledAt
        self.createdAt = createdAt
    }
}

/// Use a short-lived context so a failed insert cannot be sent by a later
/// autosave, and a failed delete cannot hide a still-pending transmission.
@MainActor
struct ScheduledMessageQueue {
    enum QueueError: Error { case timePassed, noLongerPending, unknownChannel }

    let container: ModelContainer
    private let save: (ModelContext) throws -> Void

    init(container: ModelContainer, save: @escaping (ModelContext) throws -> Void = { try $0.save() }) {
        self.container = container
        self.save = save
    }

    func enqueue(draft: inout String, profile: String, threadID: String, at date: Date) throws {
        guard date > .now else { throw QueueError.timePassed }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let entry = ScheduledMessage(deviceProfileID: profile, threadID: threadID, text: draft, scheduledAt: date)
        if threadID.hasPrefix("channel:") {
            guard let index = UInt8(threadID.dropFirst("channel:".count)),
                  let digest = ChannelDestination.current(in: container.mainContext, profile: profile, index: index)
            else { throw QueueError.unknownChannel }
            entry.channelFingerprint = digest
        }
        context.insert(entry)
        try save(context)
        draft = ""
    }

    // A cancellation in a separate context can complete during the radio read.
    func stillPending(id: UUID, profile: String, threadID: String, fingerprint: Data?, at now: Date) -> Bool {
        let context = ModelContext(container)
        let request = FetchDescriptor<ScheduledMessage>(predicate: #Predicate { $0.id == id })
        guard let row = try? context.fetch(request).first else { return false }
        return row.deviceProfileID == profile && row.threadID == threadID &&
            row.channelFingerprint == fingerprint && row.deliveryState(at: now) == .due
    }

    /// Commit both sides of the handoff before starting the transport.
    /// A crash after this save leaves a retryable send, never a second schedule.
    func handoff(id: UUID, outgoing: PersistedMessage, at now: Date) throws -> PersistentIdentifier {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let request = FetchDescriptor<ScheduledMessage>(predicate: #Predicate { $0.id == id })
        guard let entry = try context.fetch(request).first, entry.deliveryState(at: now) == .due,
              outgoing.modelContext == nil, outgoing.isOutgoing, outgoing.deliveryStatus == .sending,
              entry.deviceProfileID == outgoing.deviceProfileID, entry.threadID == outgoing.threadID,
              entry.text == outgoing.text, entry.channelFingerprint == outgoing.channelFingerprint
        else { throw QueueError.noLongerPending }
        if outgoing.kind == .channel {
            guard let index = outgoing.channelIndex, let expected = entry.channelFingerprint,
                  ChannelDestination.current(in: context, profile: entry.deviceProfileID, index: index) == expected
            else { throw QueueError.unknownChannel }
        }
        context.insert(outgoing)
        context.delete(entry)
        try save(context)
        return outgoing.persistentModelID
    }

    func cancel(id: UUID, profile: String, threadID: String) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let request = FetchDescriptor<ScheduledMessage>(predicate: #Predicate {
            $0.id == id && $0.deviceProfileID == profile && $0.threadID == threadID
        })
        guard let pending = try context.fetch(request).first else { throw QueueError.noLongerPending }
        context.delete(pending)
        try save(context)
    }
}

extension ScheduledMessage {
    enum DeliveryState { case upcoming, due, expired, restored }

    static var deliveryWindow: TimeInterval { 60 * 60 }

    func deliveryState(at now: Date) -> DeliveryState {
        if restoredForReview { return .restored }
        if scheduledAt > now { return .upcoming }
        return scheduledAt <= now.addingTimeInterval(-Self.deliveryWindow) ? .expired : .due
    }

    // Keep expired rows available for review without loading them every 30 seconds.
    @MainActor
    static func due(in context: ModelContext, profile: String, at now: Date) throws -> [ScheduledMessage] {
        let cutoff = now.addingTimeInterval(-deliveryWindow)
        return try context.fetch(FetchDescriptor<ScheduledMessage>(predicate: #Predicate {
            !$0.restoredForReview && $0.deviceProfileID == profile && $0.scheduledAt > cutoff && $0.scheduledAt <= now
        }, sortBy: [SortDescriptor(\.scheduledAt), SortDescriptor(\.createdAt)]))
    }
}
