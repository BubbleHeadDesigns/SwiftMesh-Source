//
//  MessagingCenter.swift
//  SwiftMesh
//
//  Owns sending and receiving for one device: persists every message
//  locally (the device itself keeps none), drives delivery status, posts
//  notifications (respecting mute), reassembles images, and resolves link
//  previews. Re-`attach`ed by `DeviceConnection` each time it builds a new
//  session (see DeviceConnection.swift's reconnect handling).
//

import Foundation
import MeshCore
import SwiftData
import CoreLocation
import os
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// `.error`, not `.info` like `bleLog` — deliberately, even though a missed
/// channel-name lookup isn't really an "error." Apple's unified logging does
/// not persist `.info`/`.debug` messages to disk; they're only visible if
/// Console is actively streaming live at the exact moment they fire. This
/// diagnostic needs to survive being checked well after the fact (a user
/// can't realistically have Console open and streaming at the exact moment
/// a watch alert fires), so it needs a level that's actually retrievable
/// later — confirmed live: an earlier `.info`-level version of this exact
/// diagnostic came back with zero Console search results twice in a row,
/// even on builds that should have hit this code path, because the logs
/// were never persisted in the first place, not because the path wasn't hit.
private let messagingLogger = Logger(subsystem: "dev.swiftmesh.mesh", category: "Messaging")

@MainActor
final class MessagingCenter {
    var onInitialSyncProgress: (MeshCoreSession, Int?) -> Void = { _, _ in }
    private var eventsTask: Task<Void, Never>?
    private var scheduledSendTask: Task<Void, Never>?
    weak var routeConnection: DeviceConnection?
    private weak var session: MeshCoreSession?
    private let saveIncomingChanges: (ModelContext) throws -> Void
    private let modelContext: ModelContext
    let peerMedia = PeerMediaDownload()
    private let images = ImageTransferService()
    private(set) var deviceProfileID: String = ""
    private(set) var selfDisplayName: String = ""
    private let onStatusSurfaceNeedsUpdate: @MainActor () -> Void
    /// Injected by DeviceServices. An authenticated repeater/Room admin
    /// response is console traffic, not a human conversation message.
    var shouldSuppressAdminResponse: @MainActor (Data, UInt8) -> Bool = { _, _ in false }
    /// Each relayed channel packet may reach us twice: once as raw RX-log
    /// data and once as a decoded ChannelMessage echo. Keep the first
    /// observation as the count and let the counterpart consume it, so a
    /// missing raw log still produces a useful observed-repeat count while
    /// the normal dual-event path never double-counts.
    private var rawRepeatsAwaitingEcho: [UUID: Int] = [:]
    private var echoRepeatsAwaitingRaw: [UUID: Int] = [:]

    /// Set at the start of every reconnect drain so the burst of catchup
    /// messages never fires individual notifications. A 3-second debounce
    /// after the drain completes posts a single summary notification instead.
    private var suppressingForReconnect = false
    /// Set once the session is connected and auto-fetch is running; see
    /// fireDueScheduledMessages().
    private var isReadyForScheduledSends = false
    private var checkingSchedules = false
    private var outbound: [UUID: Task<Void, Never>] = [:]

    private func interruptOutbound() {
        guard !outbound.isEmpty else { return }
        for task in outbound.values { task.cancel() }
        outbound.removeAll()
        failOrphanedSends()
    }

    private var checkingRetries: Set<UUID> = []
    /// While draining a reconnect backlog, incoming-message saves and
    /// status-surface refreshes are coalesced and flushed every
    /// `catchUpBatchSize` messages instead of once per message — each save
    /// otherwise triggers a store-change notification that re-runs every
    /// open @Query and list on the main thread.
    private weak var catchUpSession: MeshCoreSession?
    private var isBatchingCatchUp: Bool { catchUpSession != nil }
    var onMessageSaveFailureChanged: (Bool) -> Void = { _ in }
    private var saveRetryTask: Task<Void, Never>?
    private var hasMessageSaveFailure = false {
        didSet {
            if oldValue != hasMessageSaveFailure { onMessageSaveFailureChanged(hasMessageSaveFailure) }
        }
    }
    private var catchUpSaveNeeded = false
    private var catchUpStatusUpdateNeeded = false
    private static let catchUpBatchSize = 25
    private var suppressedMessageCount = 0
    private var notifDebounceTask: Task<Void, Never>?

    /// Value-type snapshot of the current profile's contact keys, so
    /// resolving a sender prefix doesn't materialize every contact row on
    /// every received message. `contactKeys` backs `findContact`; a prefix
    /// hit is confirmed with a single-row fetch (so a deleted contact can
    /// never serve stale model data) and a miss rebuilds the index (so a
    /// newly added contact is picked up at the same cost as the old
    /// fetch-everything path). `repeaterKeys` is best-effort labeling
    /// only, so it tolerates being briefly stale.
    private struct ContactKeyIndex {
        var contactKeys: [String] = []
        var repeaterKeys: [String] = []
    }
    private var contactKeyIndex: ContactKeyIndex?
    /// RX-log rows are inserted without saving (see persistRxLogEntry);
    /// this flushes them if no message save does first.
    private var rxLogFlushTask: Task<Void, Never>?
    private var lastRxLogPruneAt = Date.distantPast
    /// False once a rekey pass finds no prefix-keyed direct threads, so
    /// later passes (one per contact mirror) skip their fetch. Set again
    /// whenever handleIncomingDirect falls back to a key prefix.
    private var mayHavePrefixKeyedDirectThreads = true
    /// Resolver index of this device's repeater contacts plus every node
    /// heard advertising; rebuilt when either changes.
    private var observedRepeaterIndexCache: (revision: Int, keyCount: Int, index: RepeaterResolver.Index)?

    /// How long an unconsumed RX log entry sticks around before
    /// correlatePath gives up on it — see its header for why this exists
    /// at all. Generous on purpose: unlike the in-memory window this
    /// replaced (capped at a fixed entry count, so it could be evicted by
    /// unrelated traffic on a busy channel before its matching message
    /// ever arrived), a persisted row is cheap to keep around for a
    /// while — the cost of pruning too aggressively (losing a real match)
    /// is worse than the cost of a few stale rows for a few minutes.
    private static let rxLogRetentionWindow: TimeInterval = 300

    /// Backed by `AppSettingsView`'s `@AppStorage` keys — read directly
    /// since this class isn't a SwiftUI view.
    private var notificationsGloballyEnabled: Bool {
        UserDefaults.standard.object(forKey: "notificationsEnabled") as? Bool ?? true
    }
    private var notificationSoundEnabled: Bool {
        UserDefaults.standard.object(forKey: "hapticsEnabled") as? Bool ?? true
    }

    /// Every message that arrives while suppressing restarts the 3 s quiet
    /// timer, which on a busy channel (messages under 3 s apart) meant
    /// suppression never ended at all. The quiet period is now capped at
    /// `maxSuppression` from when it started.
    private static let maxSuppression: TimeInterval = 15
    private var suppressionStartedAt: Date?

    private func scheduleReconnectNotifDebounce() {
        notifDebounceTask?.cancel()
        let elapsed = suppressionStartedAt.map { Date.now.timeIntervalSince($0) } ?? 0
        let delay = max(0, min(3, Self.maxSuppression - elapsed))
        notifDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.flushReconnectSummary()
        }
    }

    private func flushReconnectSummary() {
        suppressingForReconnect = false
        suppressionStartedAt = nil
        let count = suppressedMessageCount
        suppressedMessageCount = 0
        notifDebounceTask = nil
        guard count > 0, notificationsGloballyEnabled else { return }
        NotificationManager.shared.postMessage(
            senderName: "SwiftMesh",
            // String(localized:) so notifications (and a paired Watch, which
            // mirrors them) follow the device language; the catalog handles
            // the singular/plural forms.
            text: String(localized: "\(count) new messages since last connected"),
            info: MessageNotificationInfo(
                deviceProfileID: deviceProfileID,
                threadID: deviceProfileID,
                peerPublicKeyHex: nil,
                channelIndex: nil
            ),
            sound: notificationSoundEnabled,
            allowsReply: false
        )
    }

    init(modelContext: ModelContext, saveIncomingChanges: @escaping (ModelContext) throws -> Void = { try $0.save() }, onStatusSurfaceNeedsUpdate: @escaping @MainActor () -> Void = {}) {
        self.saveIncomingChanges = saveIncomingChanges
        self.modelContext = modelContext
        self.onStatusSurfaceNeedsUpdate = onStatusSurfaceNeedsUpdate
    }

    func attach(session: MeshCoreSession, deviceProfileID: String, selfName: String) {
        interruptOutbound()
        images.reset()
        peerMedia.reset()
        eventsTask?.cancel()
        scheduledSendTask?.cancel()
        self.session = session
        peerMedia.attach(session, profile: deviceProfileID, context: modelContext)
        self.deviceProfileID = deviceProfileID
        self.selfDisplayName = selfName
        rawRepeatsAwaitingEcho.removeAll()
        echoRepeatsAwaitingRaw.removeAll()
        contactKeyIndex = nil
        isReadyForScheduledSends = false
        failOrphanedSends()
        pruneStaleRxLogEntries()
        scheduledSendTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.fireDueScheduledMessages()
                try? await Task.sleep(for: .seconds(30))
            }
        }

        eventsTask = Task { [weak self] in
            guard let self else { return }
            // attach() runs before session.start() (deliberately — see
            // SessionReadiness.swift): getMessage() calls fired before the
            // handshake finishes go out over a transport that isn't
            // connected yet and fail silently. Wait for .connected first —
            // confirmed live this was needed; without it the drain below
            // never actually reached the device.
            do {
                try await session.waitUntilConnected()
            } catch {
                bleLog("MessagingCenter: gave up waiting to connect: \(error)")
                return
            }
            guard !Task.isCancelled else { return }
            // On the in-memory fallback store, anything drained now would be
            // gone when the app quits; the radio only deletes a message once
            // it's been fetched, so leaving them queued there is the safe
            // choice. They'll be delivered on the next launch with a working
            // store.
            guard !AppModelContainer.isUsingInMemoryFallback else {
                bleLog("MessagingCenter: in-memory store fallback; leaving queued messages on the device")
                return
            }
            // startAutoMessageFetching() only reacts to *future*
            // .messagesWaiting events; per the package's own doc comment
            // ("For immediate polling, callers should use getMessage() or
            // consume the events directly"), anything already queued on the
            // device from before this connect needs an explicit drain here
            // to satisfy "download all available messages" on every
            // connect, not just ones that arrive from now on.
            self.suppressingForReconnect = true
            self.suppressionStartedAt = .now
            self.suppressedMessageCount = 0
            await self.drainQueuedMessages(session: session)
            // The final partial batch can fail after the radio reports an empty queue.
            // Wait for its retry before enabling the live fetcher.
            while self.hasMessageSaveFailure, self.session === session {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard !Task.isCancelled, self.session === session else { return }
            self.scheduleReconnectNotifDebounce()
            // Subscribe BEFORE enabling auto-fetch. The drain above handles
            // its own getMessage() results directly (which is why this
            // subscription can't exist during it — every result is also
            // dispatched as an event and would be handled twice), but the
            // auto-fetch loop only surfaces messages as events. Starting it
            // first left a gap in which a `messagesWaiting` → auto-drain →
            // event sequence had no app subscriber yet, and that message
            // was never stored.
            // Messages get their own never-dropping stream. Auto-fetched
            // messages exist only as events (the device queue is already
            // drained), and sharing one bounded buffer with high-rate RX-log
            // events let a busy mesh evict them during a large backlog.
            let messageFilter = EventFilter.eventType { event in
                switch event {
                case .contactMessageReceived, .roomMessageReceived, .channelMessageReceived, .channelDataReceived: true
                default: false
                }
            }
            let rxLogFilter = EventFilter.eventType { event in
                if case .rxLogData = event { true } else { false }
            }
            let messageStream = await session.reliableEvents(filter: messageFilter)
            let rxLogStream = await session.events(filter: rxLogFilter)
            await session.startAutoMessageFetching()
            // Pushes that arrived during the backlog drain above had nobody
            // listening, and the device sends each only once. Drain once more
            // now that these subscriptions will receive the results as events.
            await session.requestMessageDrain()
            guard !Task.isCancelled, self.session === session else { return }
            self.isReadyForScheduledSends = true
            await self.fireDueScheduledMessages()
            // Two streams read concurrently: RX-log entries on their own
            // task, messages on this one. (A task group with two @MainActor
            // child tasks is rejected by the region-based isolation
            // checker.) Cancelling this task ends the message loop, which
            // then cancels the RX-log reader.
            let rxLogReader = Task { @MainActor [weak self] in
                for await event in rxLogStream {
                    guard !Task.isCancelled, self?.session === session else { break }
                    self?.handle(event)
                }
            }
            for await event in messageStream {
                guard !Task.isCancelled, self.session === session else { break }
                self.handle(event)
            }
            rxLogReader.cancel()
        }
    }

    /// `attach(session:deviceProfileID:selfName:)` runs before the session
    /// has even started, so `selfName` is almost always empty on a
    /// first-ever connect — `DeviceConnection.selfInfo` hasn't been fetched
    /// yet at that point. `DeviceHub` calls this once it actually has, so
    /// mention matching (`textMentions`) has a real name to check against
    /// instead of silently never matching for the rest of the session.
    func updateSelfDisplayName(_ name: String) {
        selfDisplayName = name
    }

    /// A message still marked `.sending` when a new session attaches belongs
    /// to a send task that no longer exists (the app was killed or the link
    /// dropped mid-retry), so nothing will ever resolve it. It's marked
    /// failed, so it shows Retry instead of a spinner forever.
    private func failOrphanedSends() {
        let profileID = deviceProfileID
        let sending = DeliveryStatus.sending.rawValue
        let descriptor = FetchDescriptor<PersistedMessage>(predicate: #Predicate {
            $0.deviceProfileID == profileID && $0.isOutgoing == true && $0.deliveryStatusRawValue == sending
        })
        guard let stuck = try? modelContext.fetch(descriptor), !stuck.isEmpty else { return }
        for message in stuck { message.deliveryStatus = .failed }
        try? modelContext.save()
    }

    private func canFinish(_ message: PersistedMessage, session: MeshCoreSession) -> Bool {
        !Task.isCancelled && self.session === session && message.modelContext === modelContext &&
            !message.isDeleted && message.deviceProfileID == deviceProfileID && message.deliveryStatus == .sending
    }

    func detach() {
        interruptOutbound()
        images.reset()
        peerMedia.reset()
        eventsTask?.cancel()
        eventsTask = nil
        scheduledSendTask?.cancel()
        scheduledSendTask = nil
        isReadyForScheduledSends = false
        session = nil
    }

    /// An unresolved or rejected send stays pending until cancellation or
    /// expiration. A successful handoff consumes the schedule in the same
    /// transaction that creates its outgoing row, before any radio work.
    private func fireDueScheduledMessages() async {
        // Not before the session is up. attach() runs before the handshake,
        // so messages that came due while offline used to fire into a
        // transport that wasn't connected yet, fail, and be deleted.
        guard isReadyForScheduledSends, let session, !checkingSchedules else { return }
        checkingSchedules = true
        defer { checkingSchedules = false }
        let profile = deviceProfileID
        guard let due = try? ScheduledMessage.due(in: modelContext, profile: deviceProfileID, at: .now),
              !due.isEmpty else { return }
        for scheduled in due {
            guard !Task.isCancelled, self.session === session, isReadyForScheduledSends,
                  deviceProfileID == profile else { return }
            guard scheduled.modelContext === modelContext, !scheduled.isDeleted else { continue }
            if scheduled.threadID.hasPrefix("channel:") {
                let id = scheduled.id
                let thread = scheduled.threadID
                guard let index = UInt8(thread.dropFirst("channel:".count)),
                      let expected = scheduled.channelFingerprint,
                      await ChannelDestination.verify(expected, in: modelContext, profile: profile,
                          index: index, read: { try await session.getChannel(index: $0) }),
                      self.session === session, deviceProfileID == profile, isReadyForScheduledSends,
                      scheduled.modelContext === modelContext, !scheduled.isDeleted,
                      scheduled.id == id, scheduled.threadID == thread,
                      scheduled.channelFingerprint == expected else { continue }
            }
            // A radio read can suspend this whole batch. Even a later DM
            // may have been cancelled in another context or just expired.
            guard !Task.isCancelled, scheduled.deliveryState(at: .now) == .due else { continue }
            send(text: scheduled.text, toThreadID: scheduled.threadID, scheduledID: scheduled.id)
        }
    }

    private func stage(_ row: PersistedMessage, scheduledID: UUID?) -> PersistedMessage? {
        if let scheduledID {
            do {
                let queue = ScheduledMessageQueue(container: modelContext.container)
                let id = try queue.handoff(id: scheduledID, outgoing: row, at: .now)
                return modelContext.model(for: id) as? PersistedMessage
            } catch {
                bleLog("Scheduled send handoff rejected")
                return nil
            }
        }
        modelContext.insert(row)
        try? modelContext.save()
        return row
    }

    /// Routes free-text to whichever send path its ChatThread-formatted
    /// threadID names ("channel:<index>" / "direct:<hex>" / "room:<hex>") —
    /// shared by the scheduled-send firing loop above and MECP Acknowledge
    /// below, both of which need to reply into an arbitrary thread rather
    /// than one the caller already has a typed target for.
    /// Returns whether a message was actually queued (a row created). A
    /// direct send can still fail later over the air; this only reports
    /// whether there was a session and a resolvable target at all.
    @discardableResult
    private func send(text: String, toThreadID threadID: String, scheduledID: UUID? = nil) -> Bool {
        if threadID.hasPrefix("channel:"), let index = UInt8(threadID.dropFirst("channel:".count)) {
            return sendChannel(text: text, channelIndex: index, scheduledID: scheduledID) != nil
        } else if threadID.hasPrefix("direct:") {
            let peerHex = String(threadID.dropFirst("direct:".count))
            guard let contact = fetchContact(exactHex: peerHex) else { return false }
            return sendDirect(text: text, toContact: contact, scheduledID: scheduledID) != nil
        } else if threadID.hasPrefix("room:") {
            let roomHex = String(threadID.dropFirst("room:".count))
            guard let room = fetchContact(exactHex: roomHex) else { return false }
            return sendRoom(text: text, toRoom: room, scheduledID: scheduledID) != nil
        }
        return false
    }

    func statusSurfaceDidChange() {
        onStatusSurfaceNeedsUpdate()
    }

    // MARK: - MECP (emergency reports)

    /// Upserts an MECPIncident for a just-persisted message if its text
    /// parses as an MECP report, and returns the parsed report so the
    /// caller's notification-gating can bypass mute for a real (non-drill)
    /// MAYDAY/URGENT — see mecpBypassesMute below. Keyed by sender +
    /// severity + codes (not by message id), so a retried or
    /// multiply-heard copy of the SAME report updates lastHeardAt instead
    /// of creating a duplicate row — mirrors mesh-client's "the same
    /// report heard on several protocols appears once." Reopens a
    /// previously resolved incident if the same report recurs, matching
    /// their documented behavior for an incident that "reopens after
    /// being resolved."
    @discardableResult
    /// `senderDisplayName` is an autoclosure: it's usually a contact lookup
    /// (a full contact-table fetch on a miss) that only matters for the
    /// rare message that is an emergency report.
    private func trackMECPReportIfNeeded(in message: PersistedMessage, senderKey: String, senderDisplayName: @autoclosure () -> String) -> MECPReport? {
        let isChannel = message.kind == .channel
        guard let report = MECPReport.parse(messageText: message.text, isChannel: isChannel) else { return nil }
        let resolvedSenderDisplayName = senderDisplayName()
        let profileID = deviceProfileID
        let threadID = message.threadID

        // An acknowledgement (or beacon control) is a reply, never a new
        // incident: count it against the open report(s) it echoes instead.
        if report.isResponse {
            recordMECPAcknowledgement(report, threadID: threadID)
            return report
        }

        // Channel messages carry no sender key, so without this every
        // report on a channel with the same severity and codes, from
        // different people, collapsed into one incident keyed
        // "channel:N" that kept the first reporter's name and location.
        var senderKey = senderKey
        var senderDisplayName = resolvedSenderDisplayName
        if isChannel, let label = MECPReport.channelSenderLabel(in: message.text) {
            senderKey = "\(senderKey)/\(label.lowercased())"
            senderDisplayName = label
        }

        let codesText = report.codes.joined(separator: " ")
        let id = "\(profileID):\(threadID):\(senderKey):\(report.severity.rawValue):\(codesText)"
        let descriptor = FetchDescriptor<MECPIncident>(predicate: #Predicate { $0.id == id })
        if let existing = try? modelContext.fetch(descriptor).first {
            existing.lastHeardAt = .now
            existing.isResolved = false
            // The freetext usually carries the sender's latest position or
            // status; a resend is how they update it.
            existing.freetext = report.freetext
        } else {
            modelContext.insert(MECPIncident(
                id: id, deviceProfileID: profileID, threadID: threadID, senderKey: senderKey,
                senderDisplayName: senderDisplayName, severityRawValue: report.severity.rawValue,
                codesText: codesText, freetext: report.freetext
            ))
        }
        try? modelContext.save()

        // Real (non-drill) MAYDAY/URGENT also becomes a CoT 911 alert for
        // whichever TAK transports are enabled — same gate as the
        // mute-bypass rule, since both exist for the same reason: a drill or
        // a routine/safety report isn't an emergency a TAK operator should
        // see a map marker flash red for. Position lookup (unique-match
        // only) happens inside the gateway, shared with its periodic
        // re-send of still-open alerts.
        if mecpBypassesMute(report),
           let incident = try? modelContext.fetch(descriptor).first {
            TAKGatewayService.shared?.relayMECPAlert(incident)
        }
        return report
    }

    /// A drill never bypasses mute regardless of severity — only a real
    /// MAYDAY/URGENT does, per mesh-client's documented alert rules.
    private func mecpBypassesMute(_ report: MECPReport?) -> Bool {
        NotificationGate.bypassesMute(report)
    }

    /// Counts an overheard acknowledgement against every open incident on
    /// the same thread whose codes it echoes. An ack doesn't name whose
    /// report it answers, so matching is by thread + codes, the same
    /// information mesh-client's ACK count is built from.
    private func recordMECPAcknowledgement(_ ack: MECPReport, threadID: String) {
        guard !ack.echoedCodes.isEmpty else { return }
        let profileID = deviceProfileID
        let descriptor = FetchDescriptor<MECPIncident>(predicate: #Predicate {
            $0.deviceProfileID == profileID && $0.threadID == threadID && $0.isResolved == false
        })
        guard let open = try? modelContext.fetch(descriptor) else { return }
        var matched = false
        for incident in open where NotificationGate.acknowledgement(ack, matches: incident.codes) {
            incident.ackCount += 1
            matched = true
        }
        if matched { try? modelContext.save() }
    }

    /// Sends an `R01` acknowledgement echoing the incident's own codes,
    /// into the same thread the report was heard on, matching mesh-client's
    /// documented Acknowledge behavior ("an R01 ACK echoing the report's
    /// codes"). Returns whether it was actually queued; `ackSentAt` is only
    /// set then, so the row never claims an ack that was never sent.
    @discardableResult
    func acknowledgeMECPIncident(_ incident: MECPIncident) -> Bool {
        let ack = MECPReport.acknowledgement(of: incident.codes)
        guard send(text: ack.encoded, toThreadID: incident.threadID) else { return false }
        incident.ackSentAt = .now
        try? modelContext.save()
        return true
    }

    /// Returns the newest Room post timestamp retained for this Room Server.
    /// The server uses this as its sync watermark during keep-alive requests.
    func roomSyncSince(forRoomPublicKey key: Data) -> UInt32 {
        let roomHex = key.hexString
        let profileID = deviceProfileID
        let roomKindRawValue = MessageKind.room.rawValue
        var descriptor = FetchDescriptor<PersistedMessage>(predicate: #Predicate {
            $0.deviceProfileID == profileID
                && $0.kindRawValue == roomKindRawValue
                && $0.peerPublicKeyHex == roomHex
        }, sortBy: [SortDescriptor(\.senderTimestamp, order: .reverse)])
        // Only the newest is needed; without a limit this materialized the
        // room's entire history on every keep-alive.
        descriptor.fetchLimit = 1
        guard let timestamp = try? modelContext.fetch(descriptor).first?.senderTimestamp else { return 0 }
        return UInt32(clamping: Int64(timestamp.timeIntervalSince1970))
    }

    // MARK: - Sending

    func sendDirect(text: String, toContact contact: PersistedContact, scheduledID: UUID? = nil) -> PersistedMessage? {
        sendAcknowledged(text: text, to: contact, kind: .direct, scheduledID: scheduledID)
    }

    /// Room servers use the same ACK protocol but a separate transcript.
    func sendRoom(text: String, toRoom room: PersistedContact, scheduledID: UUID? = nil) -> PersistedMessage? {
        sendAcknowledged(text: text, to: room, kind: .room, scheduledID: scheduledID)
    }

    func announceMedia(_ attachment: any OutgoingMedia, contact: PersistedContact, target: MediaTarget,
                       expectedSession: MeshCoreSession) async -> Bool {
        let sharing = peerMedia.sharing
        guard let session, session === expectedSession, deviceProfileID == target.profile,
              sharing.messageID == nil, target.valid(in: modelContext),
              (try? await target.verify(session)) != nil else { return false }
        let requestMagic = attachment.kind.requestMagic
        let stream = await session.events(filter: .eventType { event in
            if case .rawData(let raw) = event { return raw.payload.first == requestMagic }
            return false
        })
        guard !Task.isCancelled, self.session === session, sharing.messageID == nil,
              contact.modelContext === modelContext, !contact.isDeleted, !contact.isBlocked,
              Data(hexString: contact.publicKeyHex) == target.peer, target.valid(in: modelContext),
              let message = sendAcknowledged(text: attachment.announcement, to: contact, kind: .direct,
                                             scheduledID: nil, media: target) else { return false }
        sharing.cache(attachment, message: message, target: target, session: session, context: modelContext, stream: stream)
        return true
    }

    private func sendAcknowledged(text: String, to contact: PersistedContact, kind: MessageKind,
                                  scheduledID: UUID?, media: MediaTarget? = nil) -> PersistedMessage? {
        guard let session, MeshMessageLimits.isWithinLimit(text), contact.deviceProfileID == deviceProfileID,
              !contact.isDeleted, let destination = Data(hexString: contact.publicKeyHex),
              destination.count == 32 else { return nil }
        let draft = PersistedMessage(
            deviceProfileID: deviceProfileID,
            kind: kind,
            peerPublicKeyHex: contact.publicKeyHex,
            text: text,
            senderTimestamp: .now,
            isOutgoing: true,
            deliveryStatus: .sending
        )
        guard let message = stage(draft, scheduledID: scheduledID) else { return nil }
        resolveLinkPreview(for: message)
        onStatusSurfaceNeedsUpdate()

        let id = message.id
        outbound[id] = Task {
            defer { outbound[id] = nil }
            guard canFinish(message, session: session) else { return }
            do {
                if let media {
                    guard peerMedia.sharing.messageID == id, media.valid(in: modelContext),
                          await session.currentSelfInfo?.publicKey == media.identity,
                          canFinish(message, session: session), !message.isDeletedLocally else {
                        throw CancellationError()
                    }
                }
                let observation = RouteObservation(routeConnection, session, contact)
                let (info, directOnly) = try await session.sendWithRouteEvidence(
                    to: destination,
                    text: text,
                    timestamp: message.senderTimestamp,
                    maxAttempts: media == nil ? 4 : 1,
                    floodAfter: 2,
                    maxFloodAttempts: media == nil ? 2 : 0
                )
                guard canFinish(message, session: session) else { return }
                // Persist delivery before route bookkeeping can suspend or detach.
                message.deliveryStatus = info != nil ? .acknowledged : .failed
                message.expectedAckHex = info?.expectedAck.hexString
                try? modelContext.save()
                info != nil ? HapticsPlayer.messageSent() : HapticsPlayer.failure()
                await observation?.finish(success: info != nil, sent: directOnly ? .direct : .mixed)
                return
            } catch {
                guard canFinish(message, session: session) else { return }
                message.deliveryStatus = .failed
                HapticsPlayer.failure()
            }
            try? self.modelContext.save()
        }
        return message
    }

    func sendChannel(text: String, channelIndex: UInt8, scheduledID: UUID? = nil) -> PersistedMessage? {
        // Channel broadcasts get the sending node's own advertised name
        // prepended by firmware as literal "<name>: " text inside the same
        // length-limited body — see MeshMessageLimits' own doc comment —
        // so the real budget for the user's own text is smaller than the
        // flat per-message cap direct/room messages get.
        guard let session, MeshMessageLimits.isWithinChannelLimit(text, senderName: selfDisplayName) else { return nil }
        let draft = PersistedMessage(
            deviceProfileID: deviceProfileID,
            kind: .channel,
            channelIndex: channelIndex,
            text: text,
            senderTimestamp: .now,
            isOutgoing: true,
            deliveryStatus: .sending
        )
        draft.channelFingerprint = ChannelDestination.current(in: modelContext, profile: deviceProfileID, index: channelIndex)
        guard let message = stage(draft, scheduledID: scheduledID) else { return nil }
        resolveLinkPreview(for: message)
        onStatusSurfaceNeedsUpdate()

        let id = message.id
        outbound[id] = Task {
            defer { outbound[id] = nil }
            guard canFinish(message, session: session) else { return }
            do {
                try await session.sendChannelMessage(channel: channelIndex, text: text, timestamp: message.senderTimestamp)
                // The companion accepted the broadcast for transmission.
                // Channel traffic has no protocol-level recipient or repeater
                // acknowledgement, so this is deliberately not "delivered".
                guard canFinish(message, session: session) else { return }
                message.deliveryStatus = .sent
                HapticsPlayer.messageSent()
            } catch {
                guard canFinish(message, session: session) else { return }
                message.deliveryStatus = .failed
                HapticsPlayer.failure()
            }
            try? self.modelContext.save()
        }
        return message
    }

    @discardableResult
    func sendImage(_ jpeg: Data, toChannel channelIndex: UInt8, expected: Data?) -> PersistedMessage? {
        guard let session, let expected, ImageTransferService.validJPEG(jpeg),
              ChannelDestination.current(in: modelContext, profile: deviceProfileID, index: channelIndex) == expected
        else { return nil }
        let message = PersistedMessage(
            deviceProfileID: deviceProfileID,
            kind: .channel,
            channelIndex: channelIndex,
            text: "",
            senderTimestamp: .now,
            isOutgoing: true,
            deliveryStatus: .sending,
            imageData: jpeg
        )
        message.channelFingerprint = expected
        modelContext.insert(message)
        do { try modelContext.save() } catch {
            modelContext.delete(message)
            return nil
        }
        onStatusSurfaceNeedsUpdate()

        let id = message.id
        outbound[id] = Task {
            defer { outbound[id] = nil }
            guard canFinish(message, session: session) else { return }
            do {
                guard await ChannelDestination.verify(expected, in: modelContext, profile: deviceProfileID,
                    index: channelIndex, read: { try await session.getChannel(index: $0) }) else {
                    throw ImageTransferError.destinationChanged
                }
                try await ImageTransferService.transmit(jpeg) { type, payload in
                    guard canFinish(message, session: session), !message.isDeletedLocally,
                          ChannelDestination.current(in: modelContext, profile: deviceProfileID,
                                                     index: channelIndex) == expected else {
                        throw ImageTransferError.destinationChanged
                    }
                    try await session.sendChannelData(channelIndex: channelIndex, dataType: type, payload: payload)
                }
                guard canFinish(message, session: session) else { return }
                message.deliveryStatus = .notApplicable
            } catch {
                guard canFinish(message, session: session) else { return }
                message.deliveryStatus = .failed
            }
            try? self.modelContext.save()
        }
        return message
    }

    enum RetryOutcome: Equatable {
        case queued, queuedHistoryWarning, offline, inProgress, unavailable, invalidContent, rejected, unverifiedChannel

        var wasQueued: Bool { self == .queued || self == .queuedHistoryWarning }

        var notice: String {
            switch self {
            case .unverifiedChannel: "Can’t verify the original channel. Check the channel before composing a new message."
            case .queued: "Queued for resend"
            case .queuedHistoryWarning: "Resend queued. Couldn’t save chat history."
            case .offline: "Connect this radio before resending."
            case .inProgress: "This message is still sending."
            case .unavailable: "Message or destination unavailable."
            case .invalidContent: "Can’t resend this message. Check its size or attachment."
            case .rejected: "Couldn’t queue the resend. Original kept."
            }
        }
    }

    enum RetryTarget {
        case direct(PersistedContact), room(PersistedContact), channel(UInt8), image(Data, UInt8)
    }

    func retry(_ message: PersistedMessage, contactsLookup: (String) -> PersistedContact?) async -> RetryOutcome {
        guard let session, let connection = routeConnection, connection.state == .connected,
              connection.currentSession === session, connection.profileID == deviceProfileID else { return .offline }
        guard message.modelContext === modelContext, !message.isDeleted, !message.isDeletedLocally,
              message.isOutgoing, message.deviceProfileID == deviceProfileID else { return .unavailable }
        if message.kind == .channel {
            guard message.deliveryStatus != .sending else { return .inProgress }
            let id = message.id
            guard checkingRetries.insert(id).inserted else { return .inProgress }
            defer { checkingRetries.remove(id) }
            let profile = deviceProfileID
            guard let index = message.channelIndex, let expected = message.channelFingerprint,
                  await ChannelDestination.verify(expected, in: modelContext, profile: profile,
                      index: index, read: { try await session.getChannel(index: $0) }),
                  message.modelContext === modelContext, !message.isDeleted, message.id == id,
                  message.channelIndex == index, message.channelFingerprint == expected,
                  message.kind == .channel else { return .unverifiedChannel }
            guard self.session === session, connection.currentSession === session,
                  connection.state == .connected, deviceProfileID == profile else { return .offline }
        }
        return Self.attemptRetry(message, in: modelContext, profile: deviceProfileID, senderName: selfDisplayName,
                                 contactsLookup: contactsLookup) { target in
            switch target {
            case .direct(let contact): sendDirect(text: message.text, toContact: contact)
            case .room(let room): sendRoom(text: message.text, toRoom: room)
            case .channel(let index): sendChannel(text: message.text, channelIndex: index)
            case .image(let image, let index): sendImage(image, toChannel: index, expected: message.channelFingerprint)
            }
        }
    }

    /// Validate the original before handing off. A queued resend is a new
    /// attempt, never proof of delivery or a reason to rewrite a prior ACK.
    static func attemptRetry(_ message: PersistedMessage, in context: ModelContext, profile: String,
                             senderName: String, contactsLookup: (String) -> PersistedContact?,
                             save: (ModelContext) throws -> Void = { try $0.save() },
                             enqueue: (RetryTarget) -> PersistedMessage?) -> RetryOutcome {
        guard message.modelContext === context, !message.isDeleted, !message.isDeletedLocally,
              message.deviceProfileID == profile, message.isOutgoing,
              let kind = MessageKind(rawValue: message.kindRawValue) else { return .unavailable }
        guard message.deliveryStatus != .sending else { return .inProgress }
        // Retrying the text alone would advertise media that may no longer exist.
        if kind == .direct, PeerMediaAnnouncement.parse(message.text, channelSender: false) != nil {
            return .invalidContent
        }
        let target: RetryTarget
        if let data = message.imageData {
            guard kind == .channel, let index = message.channelIndex,
                  ImageTransferService.validJPEG(data) else { return .invalidContent }
            target = .image(data, index)
        } else {
            guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  MeshMessageLimits.isWithinLimit(message.text) else { return .invalidContent }
            switch kind {
            case .direct, .room:
                guard let hex = message.peerPublicKeyHex, Data(hexString: hex)?.count == 32,
                      let contact = contactsLookup(hex), contact.modelContext === context, !contact.isDeleted,
                      contact.deviceProfileID == profile, contact.publicKeyHex == hex else { return .unavailable }
                target = kind == .direct ? .direct(contact) : .room(contact)
            case .channel:
                guard let index = message.channelIndex else { return .unavailable }
                guard MeshMessageLimits.isWithinChannelLimit(message.text, senderName: senderName) else {
                    return .invalidContent
                }
                target = .channel(index)
            }
        }
        guard enqueue(target) != nil else { return .rejected }
        do {
            // The send paths attempt their own save. If it failed, secure the
            // new row before removing a failed attempt from the transcript.
            if context.hasChanges { try save(context) }
            if message.deliveryStatus == .failed {
                context.delete(message)
                try save(context)
            }
            return .queued
        } catch {
            // The transport may already be active. Never invite a second send.
            return .queuedHistoryWarning
        }
    }

    /// Drains any messages already queued on the device as of connect time.
    /// Mirrors the package's own internal `runAutoMessageDrainLoop` pattern
    /// (getMessage() until .noMoreMessages, with a short pause between
    /// reads) since that loop only runs internally in reaction to a
    /// .messagesWaiting event — nothing else in the package proactively
    /// drains on attach.
    /// Re-keys direct threads that were created for a sender we didn't know
    /// yet. `handleIncomingDirect` falls back to the 6-byte wire prefix as
    /// `peerPublicKeyHex` when no `PersistedContact` matches — which is
    /// exactly what happens when the first-connect message drain races the
    /// contact mirror and wins. Those messages used to stay in a permanent
    /// `direct:<12 hex chars>` thread, separate from the real contact's
    /// thread, forever. ContactSyncService calls this after each mirror pass.
    func rekeyPrefixKeyedDirectThreads() {
        let profileID = deviceProfileID
        guard !profileID.isEmpty, mayHavePrefixKeyedDirectThreads else { return }
        let descriptor = FetchDescriptor<PersistedMessage>(predicate: #Predicate {
            $0.deviceProfileID == profileID && $0.kindRawValue == "direct" && $0.peerPublicKeyHex != nil
        })
        guard let messages = try? modelContext.fetch(descriptor) else { return }
        // A full public key is 64 hex characters; anything shorter is a
        // prefix we fell back to.
        let prefixKeyed = messages.filter { ($0.peerPublicKeyHex?.count ?? 64) < 64 }
        guard !prefixKeyed.isEmpty else {
            mayHavePrefixKeyedDirectThreads = false
            return
        }
        var resolved: [String: String] = [:]
        var changed = false
        for message in prefixKeyed {
            guard let prefix = message.peerPublicKeyHex else { continue }
            let fullKey: String?
            if let cached = resolved[prefix] {
                fullKey = cached
            } else {
                fullKey = findContact(byPrefixHex: prefix)?.publicKeyHex
                if let fullKey { resolved[prefix] = fullKey }
            }
            guard let fullKey else { continue }
            message.peerPublicKeyHex = fullKey
            changed = true
        }
        if changed {
            try? modelContext.save()
            onStatusSurfaceNeedsUpdate()
        }
    }

    func persistIncoming() {
        catchUpSaveNeeded = true
        if !isBatchingCatchUp { flushCatchUpBatch() }
    }

    private func incomingStatusChanged() {
        if isBatchingCatchUp || hasMessageSaveFailure {
            catchUpStatusUpdateNeeded = true
        } else {
            onStatusSurfaceNeedsUpdate()
        }
    }

    private func flushCatchUpBatch() {
        if catchUpSaveNeeded {
            do {
                try saveIncomingChanges(modelContext)
                catchUpSaveNeeded = false
                hasMessageSaveFailure = false
                saveRetryTask?.cancel()
                saveRetryTask = nil
            } catch {
                if !hasMessageSaveFailure {
                    messagingLogger.error("Saving incoming messages failed: \(error.localizedDescription)")
                }
                hasMessageSaveFailure = true
                if saveRetryTask == nil {
                    saveRetryTask = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                        self?.saveRetryTask = nil
                        self?.flushCatchUpBatch()
                    }
                }
                return
            }
        }
        if catchUpStatusUpdateNeeded {
            catchUpStatusUpdateNeeded = false
            onStatusSurfaceNeedsUpdate()
        }
    }

    /// Fewer than the session's own `MessageFetchRetry.maxConsecutiveFailures`:
    /// see the comment in `drainQueuedMessages`.
    private static let maxBacklogFetchFailures = 3

    private func drainQueuedMessages(session: MeshCoreSession) async {
        catchUpSession = session
        onInitialSyncProgress(session, 0)
        var sinceFlush = 0
        var total = 0
        let started = Date()
        defer {
            onInitialSyncProgress(session, nil)
            if catchUpSession === session {
                catchUpSession = nil
                flushCatchUpBatch()
            }
            bleLog("MessagingCenter: backlog drain handled \(total) messages in \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
        }
        // A single failed fetch (e.g. a timeout right after a reconnect)
        // shouldn't abandon the backlog, so retry briefly. Kept short on
        // purpose: nothing listens for `messagesWaiting` pushes until this
        // returns (see attach()), and attach() requests one more drain through
        // the session's auto-fetch once it is listening, which picks up
        // anything this pass gave up on. A dead link fails straight away.
        var failures = 0
        while !Task.isCancelled, self.session === session {
            if hasMessageSaveFailure {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                continue
            }
            let result: MessageResult
            do {
                result = try await session.getMessage()
                guard self.session === session else { return }
                failures = 0
            } catch {
                failures += 1
                bleLog("MessagingCenter: backlog fetch failed (\(failures)/\(Self.maxBacklogFetchFailures)): \(error)")
                if case MeshTransportError.notConnected = error { break }
                guard failures < Self.maxBacklogFetchFailures, !Task.isCancelled else { break }
                try? await Task.sleep(for: MessageFetchRetry.delay(afterFailures: failures))
                continue
            }
            switch result {
            case .noMoreMessages:
                return
            case let .contactMessage(msg):
                handleIncomingDirect(msg)
            case let .roomMessage(msg):
                handleIncomingRoom(msg)
            case let .channelMessage(msg):
                handleIncomingChannel(msg)
            case let .channelDatagram(datagram):
                if let (_, imageData) = images.handle(datagram) {
                    handleIncomingImage(imageData, channelIndex: datagram.channelIndex, snr: datagram.snr)
                }
            }
            // Just enough of a gap to let the main actor persist and render
            // the message; this used to be 100ms per message, which dominated
            // the time to clear a large reconnect backlog.
            sinceFlush += 1
            total += 1
            onInitialSyncProgress(session, total)
            if sinceFlush >= Self.catchUpBatchSize {
                sinceFlush = 0
                flushCatchUpBatch()
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - Receiving

    private func handle(_ event: MeshEvent) {
        switch event {
        case let .contactMessageReceived(msg):
            handleIncomingDirect(msg)
        case let .roomMessageReceived(msg):
            handleIncomingRoom(msg)
        case let .channelMessageReceived(msg):
            handleIncomingChannel(msg)
        case let .channelDataReceived(datagram):
            if let (_, imageData) = images.handle(datagram) {
                handleIncomingImage(imageData, channelIndex: datagram.channelIndex, snr: datagram.snr)
            }
        case let .rxLogData(entry):
            recordHeatmapSampleIfNeeded(entry)
            persistRxLogEntry(entry)
        default:
            break
        }
    }

    /// Backed by MapTabView's "Record Signal Heatmap" toggle — an
    /// @AppStorage key read directly here (same pattern as
    /// `notificationsGloballyEnabled` above) since this isn't a SwiftUI
    /// view. Unlike `persistRxLogEntry` below, which only stores the two
    /// payload kinds `correlatePath` looks up, every RX-log entry carries a
    /// raw SNR regardless of payload type — adverts and control traffic
    /// included — so this records against the broadest possible signal a
    /// real coverage map needs, not just decoded messages. Silently a
    /// no-op with no location fix yet or while the toggle is off; this is
    /// diagnostic/local data, not something worth surfacing an error for.
    private func recordHeatmapSampleIfNeeded(_ entry: ParsedRxLogData) {
        guard UserDefaults.standard.bool(forKey: "isRecordingSignalHeatmap"),
              let snr = entry.snr,
              let coordinate = LocationManager.shared.currentLocation
        else { return }
        // Thin: a busy mesh can deliver several packets per second while
        // the phone sits still. Keep at most one sample per interval at
        // roughly the same spot; moving on starts a new sample right away.
        let now = Date.now
        if let last = lastHeatmapSample,
           now.timeIntervalSince(last.at) < Self.heatmapMinInterval,
           Self.approximateMeters(from: last.coordinate, to: coordinate) < Self.heatmapMinDistanceMeters {
            return
        }
        lastHeatmapSample = (coordinate, now)
        modelContext.insert(HeatmapSample(
            deviceProfileID: deviceProfileID,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            snr: snr,
            rssi: entry.rssi
        ))
        heatmapInsertsSinceSave += 1
        // Batch saves instead of one disk write per packet.
        if heatmapInsertsSinceSave >= 20 || now.timeIntervalSince(lastHeatmapSave) >= 10 {
            heatmapInsertsSinceSave = 0
            lastHeatmapSave = now
            pruneHeatmapSamplesIfNeeded()
            try? modelContext.save()
        }
    }

    private var lastHeatmapSample: (coordinate: CLLocationCoordinate2D, at: Date)?
    private var heatmapInsertsSinceSave = 0
    private var lastHeatmapSave = Date.distantPast
    private static let heatmapMinInterval: TimeInterval = 5
    private static let heatmapMinDistanceMeters: Double = 15
    /// Upper bound on stored samples per device; oldest are dropped first.
    static let heatmapSampleCap = 20_000

    private func pruneHeatmapSamplesIfNeeded() {
        let profileID = deviceProfileID
        let predicate = #Predicate<HeatmapSample> { $0.deviceProfileID == profileID }
        guard let count = try? modelContext.fetchCount(FetchDescriptor(predicate: predicate)),
              count > Self.heatmapSampleCap
        else { return }
        var oldest = FetchDescriptor(predicate: predicate, sortBy: [SortDescriptor(\.recordedAt)])
        oldest.fetchLimit = count - Self.heatmapSampleCap
        for sample in (try? modelContext.fetch(oldest)) ?? [] {
            modelContext.delete(sample)
        }
    }

    /// Equirectangular approximation; plenty for a 15 m threshold.
    private static func approximateMeters(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let metersPerDegree = 111_320.0
        let dLat = (b.latitude - a.latitude) * metersPerDegree
        let dLon = (b.longitude - a.longitude) * metersPerDegree * cos(a.latitude * .pi / 180)
        return (dLat * dLat + dLon * dLon).squareRoot()
    }

    /// Only .textMessage/.groupText entries are worth persisting — those
    /// are the only payload kinds correlatePath ever looks up (see its
    /// header). Everything else (acks, adverts, control traffic, etc.)
    /// is dropped here rather than growing a table this feature never
    /// reads from.
    private func persistRxLogEntry(_ entry: ParsedRxLogData) {
        guard entry.payloadType == .textMessage || entry.payloadType == .groupText else { return }
        // A returned copy of our own group broadcast is the only reliable
        // evidence that a repeater forwarded it. Count it directly from the
        // raw RX-log packet before storing entries for inbound-path matching.
        if entry.payloadType == .groupText, recordObservedOutgoingChannelRepeat(from: entry) {
            return
        }
        modelContext.insert(PersistedRxLogEntry(
            deviceProfileID: deviceProfileID,
            payloadTypeRawValue: entry.payloadType.rawValue,
            pathLengthRawValue: entry.pathLength,
            pathNodesHex: Data(entry.pathNodes).hexString,
            snr: entry.snr,
            rssi: entry.rssi,
            senderPublicKeyPrefixHex: entry.senderPubkeyPrefix?.hexString,
            packetHash: entry.packetHash
        ))
        // No save per packet: a text packet is almost always followed by
        // the decoded message, whose save commits this row too (fetches
        // see pending inserts). Saving here posted ModelContext.didSave for
        // every overheard packet, and every listener re-ran. A delayed
        // flush covers packets that never become a message.
        if rxLogFlushTask == nil {
            rxLogFlushTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard let self else { return }
                self.rxLogFlushTask = nil
                if self.modelContext.hasChanges { try? self.modelContext.save() }
            }
        }
        // Housekeeping used to run only at attach, so a long session grew
        // this table (and the per-message correlatePath scan) without bound.
        if Date.now.timeIntervalSince(lastRxLogPruneAt) > 600 {
            lastRxLogPruneAt = .now
            pruneStaleRxLogEntries()
        }
    }

    /// Recovers the actual sequence of hop hashes a specific incoming
    /// message crossed. `ContactMessage`/`ChannelMessage` only carry
    /// `pathLength` — a hop *count* — because that's genuinely all the
    /// decoded-text wire format has room for (confirmed against the
    /// package's own documented binary layout). The RX log stream sees
    /// the same physical packet at a lower level and DOES carry the real
    /// per-hop hashes (`ParsedRxLogData.pathNodes`, persisted into
    /// `PersistedRxLogEntry` above) — this looks up the stored entry for
    /// the same reception (same payload kind, matching hop count, closest
    /// SNR within a tight tolerance, within the retention window), deletes
    /// it once matched (a row is only ever a candidate for one message),
    /// and decodes its hop bytes into a hex string.
    ///
    /// Best-effort by nature: a packet the device never pushed an RX log
    /// entry for at all (most commonly, one received while this app was
    /// fully disconnected — the device doesn't replay historical RX log
    /// on reconnect) has nothing here to match, regardless of how durable
    /// the store is. That's a hard protocol limit, not a persistence gap —
    /// confirmed the same limit applies to MeshCore One's own
    /// RxLogEntry-backed implementation.
    ///
    /// Also returns a "heard repeats" count: every OTHER stored entry that
    /// shares the matched entry's `packetHash` is a separate time this
    /// device heard the identical logical packet relayed by another node
    /// (the hash stays stable across hops — see PersistedRxLogEntry
    /// .packetHash). All of them are consumed here alongside the primary
    /// match, not just the one used for the path.
    private func correlatePath(payloadType: PayloadType, snr: Double?, pathLength: UInt8) -> (pathHex: String?, heardRepeats: Int, rssi: Int?, senderPrefixHex: String?) {
        guard let snr else { return (nil, 0, nil, nil) }
        let profileID = deviceProfileID
        let typeRaw = payloadType.rawValue
        let cutoff = Date.now.addingTimeInterval(-Self.rxLogRetentionWindow)
        let descriptor = FetchDescriptor<PersistedRxLogEntry>(predicate: #Predicate {
            $0.deviceProfileID == profileID && $0.payloadTypeRawValue == typeRaw
                && $0.pathLengthRawValue == pathLength && $0.receivedAt >= cutoff
        })
        guard let candidates = try? modelContext.fetch(descriptor), !candidates.isEmpty else { return (nil, 0, nil, nil) }
        guard let best = candidates.min(by: { abs(($0.snr ?? .nan) - snr) < abs(($1.snr ?? .nan) - snr) }),
              abs((best.snr ?? .nan) - snr) < 0.01
        else { return (nil, 0, nil, nil) }

        let repeats = candidates.filter { $0.packetHash == best.packetHash }
        for entry in repeats { modelContext.delete(entry) }
        // Deliberately no save here: every caller inserts the correlated
        // message and saves immediately after, which persists these deletes
        // in the same transaction instead of two disk writes per message.

        guard let decoded = decodePathLen(pathLength), decoded.hashSize > 0,
              let bytes = Data(hexString: best.pathNodesHex), !bytes.isEmpty
        else { return (nil, repeats.count - 1, best.rssi, best.senderPublicKeyPrefixHex) }
        let hops = stride(from: 0, to: bytes.count, by: decoded.hashSize).compactMap { start -> String? in
            guard start + decoded.hashSize <= bytes.count else { return nil }
            return bytes[bytes.startIndex + start..<bytes.startIndex + start + decoded.hashSize].hexString
        }
        return (hops.isEmpty ? nil : hops.joined(separator: ","), repeats.count - 1, best.rssi, best.senderPublicKeyPrefixHex)
    }

    /// Prune on attach and opportunistically during sustained RX traffic.
    private func pruneStaleRxLogEntries() {
        let cutoff = Date.now.addingTimeInterval(-Self.rxLogRetentionWindow)
        do {
            try PersistedRxLogEntry.prune(in: modelContext, profileID: deviceProfileID, before: cutoff)
        } catch {
            messagingLogger.error("Could not prune expired RX correlation records")
        }
    }

    /// Marks a message hidden-and-read when it matches a keyword filter.
    /// Returns whether it did, so the caller skips the notification.
    private func applyKeywordFilter(to message: PersistedMessage, isChannel: Bool) -> Bool {
        guard KeywordFilter.shouldFilter(message.text, isChannel: isChannel) else { return false }
        message.isKeywordFiltered = true
        message.isRead = true
        return true
    }

    /// Compare the wire identity before filters, notifications or automations.
    /// A missing sender clock cannot distinguish two legitimate identical posts.
    static func isReplay(_ row: PersistedMessage, in context: ModelContext) -> Bool {
        let date = row.senderTimestamp
        guard date.timeIntervalSince1970 > 0 else { return false }
        let profile = row.deviceProfileID
        let kind = row.kindRawValue
        let slot = row.channelIndex
        let type = row.textTypeRawValue
        let body = row.text
        let request = FetchDescriptor<PersistedMessage>(predicate: #Predicate {
            $0.deviceProfileID == profile && $0.channelIndex == slot &&
            $0.senderTimestamp == date && !$0.isOutgoing && $0.kindRawValue == kind &&
            $0.textTypeRawValue == type && $0.text == body
        })
        guard let candidates = try? context.fetch(request) else { return false }
        return candidates.contains { previous in
            if let peer = row.peerPublicKeyHex, let prior = previous.peerPublicKeyHex {
                // The contact list may have resolved the six-byte prefix since receipt.
                return peer == prior || (min(peer.count, prior.count) == 12 && peer.prefix(12) == prior.prefix(12))
            }
            guard row.kind == .channel, previous.channelFingerprint == row.channelFingerprint else { return false }
            if let sender = row.senderPublicKeyPrefixHex, let prior = previous.senderPublicKeyPrefixHex {
                return sender == prior
            }
            return body.contains(": ")
        }
    }

    private func handleIncomingDirect(_ msg: ContactMessage) {
        if shouldSuppressAdminResponse(msg.senderPublicKeyPrefix, msg.textType) {
            return
        }
        let prefixHex = msg.senderPublicKeyPrefix.hexString
        let contact = findContact(byPrefixHex: prefixHex)
        // Block only hid the contact from lists and the new-chat picker —
        // nothing on the receive side ever checked it, so a blocked
        // contact's direct messages were still stored, counted unread,
        // previewed, and notified regardless.
        if contact?.isBlocked == true {
            return
        }
        let peerHex = contact?.publicKeyHex ?? prefixHex
        if contact == nil { mayHavePrefixKeyedDirectThreads = true }
        let correlated = correlatePath(payloadType: .textMessage, snr: msg.snr, pathLength: msg.pathLength)

        let message = PersistedMessage(
            deviceProfileID: deviceProfileID,
            kind: .direct,
            peerPublicKeyHex: peerHex,
            senderPublicKeyPrefixHex: correlated.senderPrefixHex,
            // A TXT_TYPE_CLI_COMMAND from a contact we haven't granted Remote
            // CLI: the firmware hands it to the user as a message instead of
            // running it. Label it so it isn't mistaken for chat.
            text: msg.textType == TextType.cliCommand.rawValue ? "Remote CLI request (not run): \(msg.text)" : msg.text,
            textTypeRawValue: msg.textType,
            senderTimestamp: msg.senderTimestamp,
            isOutgoing: false,
            deliveryStatus: .notApplicable,
            snr: msg.snr,
            rssi: correlated.rssi,
            pathLength: msg.pathLength,
            pathHopsHex: correlated.pathHex,
            heardRepeats: correlated.heardRepeats
        )
        guard !Self.isReplay(message, in: modelContext) else { return }
        let keywordFiltered = applyKeywordFilter(to: message, isChannel: false)
        modelContext.insert(message)
        if let contact, let snr = msg.snr {
            contact.bestRecordedSNR = max(contact.bestRecordedSNR ?? snr, snr)
        }
        persistIncoming()
        resolveLinkPreview(for: message)
        incomingStatusChanged()
        let mecpReport = trackMECPReportIfNeeded(in: message, senderKey: peerHex, senderDisplayName: contact?.advertisedName ?? "Unknown node")

        let shouldNotifyForDirect = !keywordFiltered && NotificationGate.shouldNotify(
            level: peerNotificationLevel(peerHex), mentioned: true, report: mecpReport
        )
        // A real MAYDAY/URGENT is never folded into the "N new messages"
        // reconnect summary; it falls through to its own alert below.
        if suppressingForReconnect && !mecpBypassesMute(mecpReport) {
            // Only count messages that would actually have been eligible
            // for a live notification — this used to increment for every
            // suppressed message regardless of that conversation's own
            // mute setting, so a reconnect containing exclusively
            // muted-conversation traffic still produced a "N new
            // messages" summary notification.
            if shouldNotifyForDirect {
                suppressedMessageCount += 1
            }
            scheduleReconnectNotifDebounce()
        } else if shouldNotifyForDirect {
            HapticsPlayer.messageReceived()
            if notificationsGloballyEnabled {
                NotificationManager.shared.postMessage(
                    senderName: contact?.advertisedName ?? String(localized: "Unknown node"),
                    text: msg.text,
                    info: MessageNotificationInfo(
                        deviceProfileID: deviceProfileID,
                        threadID: message.threadID,
                        peerPublicKeyHex: peerHex,
                        channelIndex: nil
                    ),
                    sound: notificationSoundEnabled,
                    emergency: mecpBypassesMute(mecpReport) ? mecpReport : nil
                )
            }
        }
        if !keywordFiltered {
            MessageAutomationRunner.handle(
                senderName: contact?.advertisedName,
                conversationName: contact?.advertisedName ?? String(localized: "Unknown node"),
                text: msg.text,
                isBacklog: suppressingForReconnect,
                alreadyNotified: !suppressingForReconnect && shouldNotifyForDirect && notificationsGloballyEnabled,
                info: MessageNotificationInfo(
                    deviceProfileID: deviceProfileID, threadID: message.threadID,
                    peerPublicKeyHex: peerHex, channelIndex: nil
                )
            )
        }
    }

    private func handleIncomingRoom(_ msg: RoomMessage) {
        let roomPrefixHex = msg.roomPublicKeyPrefix.hexString
        guard let room = findContact(byPrefixHex: roomPrefixHex), room.typeRawValue == ContactType.room.rawValue else { return }
        // Room Servers resend history after a keep-alive or reconnect. Keep
        // the same post from growing the local timeline or unread count.
        let roomHex = room.publicKeyHex
        let profileID = deviceProfileID
        let roomKindRawValue = MessageKind.room.rawValue
        // Matched in the predicate (with fetchLimit 1) rather than by
        // fetching every post in the room and scanning in memory: a Room
        // Server resending its history made that O(n^2) on the main actor.
        let authorPrefixHex: String? = msg.authorPublicKeyPrefix.hexString
        let postTimestamp = msg.senderTimestamp
        let postText = msg.text
        var existingDescriptor = FetchDescriptor<PersistedMessage>(predicate: #Predicate {
            $0.deviceProfileID == profileID
                && $0.kindRawValue == roomKindRawValue
                && $0.peerPublicKeyHex == roomHex
                && $0.isOutgoing == false
                && $0.roomAuthorPrefixHex == authorPrefixHex
                && $0.senderTimestamp == postTimestamp
                && $0.text == postText
        })
        existingDescriptor.fetchLimit = 1
        if let count = try? modelContext.fetchCount(existingDescriptor), count > 0 {
            return
        }
        let correlated = correlatePath(payloadType: .textMessage, snr: msg.snr, pathLength: msg.pathLength)
        let roomMentioned = Self.textMentions(selfDisplayName, in: msg.text)
        let message = PersistedMessage(
            deviceProfileID: deviceProfileID,
            kind: .room,
            peerPublicKeyHex: room.publicKeyHex,
            senderPublicKeyPrefixHex: correlated.senderPrefixHex,
            roomAuthorPrefixHex: msg.authorPublicKeyPrefix.hexString,
            text: msg.text,
            textTypeRawValue: msg.textType,
            senderTimestamp: msg.senderTimestamp,
            isOutgoing: false,
            deliveryStatus: .notApplicable,
            snr: msg.snr,
            rssi: correlated.rssi,
            pathLength: msg.pathLength,
            pathHopsHex: correlated.pathHex,
            heardRepeats: correlated.heardRepeats,
            isMention: roomMentioned
        )
        let keywordFiltered = applyKeywordFilter(to: message, isChannel: false)
        modelContext.insert(message)
        if let snr = msg.snr {
            room.bestRecordedSNR = max(room.bestRecordedSNR ?? snr, snr)
        }
        persistIncoming()
        resolveLinkPreview(for: message)
        incomingStatusChanged()
        let authorKeyHex = msg.authorPublicKeyPrefix.hexString
        let mecpReport = trackMECPReportIfNeeded(
            in: message, senderKey: authorKeyHex,
            senderDisplayName: findContact(byPrefixHex: authorKeyHex)?.advertisedName ?? room.advertisedName
        )

        let roomNotificationLevel = peerNotificationLevel(room.publicKeyHex)
        let shouldNotifyForRoom = !keywordFiltered && NotificationGate.shouldNotify(
            level: roomNotificationLevel, mentioned: roomMentioned, report: mecpReport
        )
        // A real MAYDAY/URGENT is never folded into the "N new messages"
        // reconnect summary; it falls through to its own alert below.
        if suppressingForReconnect && !mecpBypassesMute(mecpReport) {
            if shouldNotifyForRoom {
                suppressedMessageCount += 1
            }
            scheduleReconnectNotifDebounce()
        } else if shouldNotifyForRoom {
            HapticsPlayer.messageReceived()
            if notificationsGloballyEnabled {
                // A post the room wrote itself (room.post, firmware 1.18)
                // is flagged as an announcement rather than shown as if a
                // member had said it.
                let isAnnouncement = RoomAnnouncement.isAnnouncement(
                    authorPrefixHex: msg.authorPublicKeyPrefix.hexString,
                    roomKeyHex: room.publicKeyHex
                )
                NotificationManager.shared.postMessage(
                    senderName: isAnnouncement
                        ? String(localized: "\(room.advertisedName) · Announcement")
                        : room.advertisedName,
                    text: msg.text,
                    info: MessageNotificationInfo(
                        deviceProfileID: deviceProfileID,
                        threadID: message.threadID,
                        peerPublicKeyHex: room.publicKeyHex,
                        channelIndex: nil
                    ),
                    sound: notificationSoundEnabled,
                    isMention: roomMentioned,
                    emergency: mecpBypassesMute(mecpReport) ? mecpReport : nil
                )
            }
        }
        if !keywordFiltered {
            MessageAutomationRunner.handle(
                senderName: findContact(byPrefixHex: authorKeyHex)?.advertisedName,
                conversationName: room.advertisedName,
                text: msg.text,
                isBacklog: suppressingForReconnect,
                alreadyNotified: !suppressingForReconnect && shouldNotifyForRoom && notificationsGloballyEnabled,
                info: MessageNotificationInfo(
                    deviceProfileID: deviceProfileID, threadID: message.threadID,
                    peerPublicKeyHex: room.publicKeyHex, channelIndex: nil
                )
            )
        }
    }

    private func handleIncomingChannel(_ msg: ChannelMessage) {
        // A repeater can send our own channel packet back to the companion.
        // Treat that as observed relay evidence for the original outbound
        // message rather than rendering a duplicate message in the channel.
        if isObservedOutgoingChannelEcho(msg) {
            return
        }

        // Channel labels such as `Name: message` are presentation text, not
        // authenticated identity. This local filter is deliberately applied
        // only to rendering/storage/notifications for future messages.
        if ClaimedChannelSender.isHidden(
            text: msg.text,
            deviceProfileID: deviceProfileID,
            channelIndex: msg.channelIndex,
            in: modelContext
        ) {
            return
        }

        let correlated = correlatePath(payloadType: .groupText, snr: msg.snr, pathLength: msg.pathLength)
        let mentioned = Self.textMentions(selfDisplayName, in: msg.text)
        let message = PersistedMessage(
            deviceProfileID: deviceProfileID,
            kind: .channel,
            channelIndex: msg.channelIndex,
            senderPublicKeyPrefixHex: correlated.senderPrefixHex,
            text: msg.text,
            textTypeRawValue: msg.textType,
            senderTimestamp: msg.senderTimestamp,
            isOutgoing: false,
            deliveryStatus: .notApplicable,
            snr: msg.snr,
            rssi: correlated.rssi,
            pathLength: msg.pathLength,
            pathHopsHex: correlated.pathHex,
            heardRepeats: correlated.heardRepeats,
            isMention: mentioned
        )
        message.channelFingerprint = ChannelDestination.current(in: modelContext, profile: deviceProfileID, index: msg.channelIndex)
        guard !Self.isReplay(message, in: modelContext) else { return }
        let keywordFiltered = applyKeywordFilter(to: message, isChannel: true)
        modelContext.insert(message)
        persistIncoming()
        resolveLinkPreview(for: message)
        incomingStatusChanged()
        let channelSenderKey = correlated.senderPrefixHex ?? "channel:\(msg.channelIndex)"
        let mecpReport = trackMECPReportIfNeeded(
            in: message, senderKey: channelSenderKey,
            senderDisplayName: correlated.senderPrefixHex.flatMap { findContact(byPrefixHex: $0)?.advertisedName } ?? "Channel \(msg.channelIndex)"
        )

        // A watched sender forces a notification even over a muted or
        // Mentions Only channel — that's the whole point of watching a
        // specific person rather than the channel as a whole. Global
        // across every channel (not scoped like ChannelSenderFilter's
        // hide list), per the user's explicit request.
        let watched = ClaimedChannelSender.isWatched(
            text: msg.text,
            deviceProfileID: deviceProfileID,
            in: modelContext
        )
        let channel = channelRecord(msg.channelIndex)
        let notificationLevel = notificationLevel(for: channel)
        let shouldNotify = !keywordFiltered && NotificationGate.shouldNotify(
            level: notificationLevel, mentioned: mentioned, watchedSender: watched, report: mecpReport
        )
        // A real MAYDAY/URGENT is never folded into the "N new messages"
        // reconnect summary; it falls through to its own alert below.
        if suppressingForReconnect && !mecpBypassesMute(mecpReport) {
            if shouldNotify {
                suppressedMessageCount += 1
            }
            scheduleReconnectNotifDebounce()
        } else if shouldNotify && notificationsGloballyEnabled {
            if channel == nil {
                let profileID = deviceProfileID
                let index = msg.channelIndex
                let summary = knownChannelsDebugSummary()
                messagingLogger.error("no PersistedChannel for profile \(profileID, privacy: .public) index \(index, privacy: .public) at notify time — falling back to \"Channel \(index, privacy: .public)\". \(summary, privacy: .public)")
            }
            NotificationManager.shared.postMessage(
                senderName: channel?.name ?? String(localized: "Channel \(msg.channelIndex)"),
                text: msg.text,
                info: MessageNotificationInfo(
                    deviceProfileID: deviceProfileID,
                    threadID: message.threadID,
                    peerPublicKeyHex: nil,
                    channelIndex: msg.channelIndex
                ),
                sound: notificationSoundEnabled,
                isMention: mentioned,
                emergency: mecpBypassesMute(mecpReport) ? mecpReport : nil
            )
        }
        if !keywordFiltered {
            // Channel text arrives as "Name: message"; the claimed name is
            // presentation text, not a verified identity. Rules see the
            // sender and the body apart, so Containing "Summit" doesn't
            // match everything Summit posts, and a shortcut gets the body.
            let claimed = ClaimedChannelSender.parse(from: msg.text)
            let body = claimed != nil
                ? (ChannelTextPrefix.split(msg.text).map { String($0.body).trimmingCharacters(in: .whitespaces) } ?? msg.text)
                : msg.text
            MessageAutomationRunner.handle(
                senderName: claimed?.displayName,
                conversationName: channel?.name ?? String(localized: "Channel \(msg.channelIndex)"),
                text: body,
                isBacklog: suppressingForReconnect,
                alreadyNotified: !suppressingForReconnect && shouldNotify && notificationsGloballyEnabled,
                info: MessageNotificationInfo(
                    deviceProfileID: deviceProfileID, threadID: message.threadID,
                    peerPublicKeyHex: nil, channelIndex: msg.channelIndex
                )
            )
        }
    }

    /// Recognizes a high-level channel echo so it is not displayed as a new
    /// inbound chat message. It is also a valid observed-relay signal when
    /// firmware does not emit a matching raw RX-log record.
    private func isObservedOutgoingChannelEcho(_ received: ChannelMessage) -> Bool {
        let profileID = deviceProfileID
        let channelIndex = received.channelIndex
        // A genuine echo is OUR packet coming back, so it carries the exact
        // wire timestamp we sent (`sendChannel` passes the persisted
        // `senderTimestamp` straight into the command, truncated to whole
        // seconds on the wire) — the only legitimate delta is that
        // sub-second truncation. This used to accept ±300 s, which meant a
        // different person posting the same short text ("ok", "yes", a
        // shared link) within five minutes of ours was silently swallowed
        // as an echo and never shown. Relay latency does NOT widen this
        // window: a late echo still carries the original timestamp.
        let earliestEcho = received.senderTimestamp.addingTimeInterval(-Self.channelEchoTolerance)
        let latestEcho = received.senderTimestamp.addingTimeInterval(Self.channelEchoTolerance)
        let descriptor = FetchDescriptor<PersistedMessage>(predicate: #Predicate {
            $0.deviceProfileID == profileID && $0.channelIndex == channelIndex
                && $0.isOutgoing == true && $0.isDeletedLocally == false
                && $0.senderTimestamp >= earliestEcho && $0.senderTimestamp <= latestEcho
        }, sortBy: [SortDescriptor(\.senderTimestamp, order: .reverse)])

        guard let outgoing = try? modelContext.fetch(descriptor).first(where: {
            channelEchoBodies(received.text).contains($0.text)
                && abs($0.senderTimestamp.timeIntervalSince(received.senderTimestamp)) <= Self.channelEchoTolerance
        }) else {
            return false
        }
        recordObservedOutgoingChannelRepeat(outgoing, source: .decodedEcho)
        return true
    }

    /// How far an inbound channel packet's wire timestamp may differ from one
    /// of our own outgoing messages and still be treated as an echo of it.
    /// The wire carries whole seconds and we persist sub-second `Date`s, so
    /// anything under about a second is truncation; two seconds leaves slack
    /// for that without re-opening the "swallow other people's identical
    /// text" hole the old ±300 s window had.
    static let channelEchoTolerance: TimeInterval = 2

    private enum ObservedRepeatSource {
        case rawLog
        case decodedEcho
    }

    private func recordObservedOutgoingChannelRepeat(
        _ message: PersistedMessage,
        source: ObservedRepeatSource,
        repeaterPublicKeys: [String] = [],
        observedPathHex: String? = nil
    ) {
        // Every physical relay is reported twice — once as a raw RX-log
        // packet, once as a decoded ChannelMessage echo — and this pairing
        // exists to count that ONE relay ONCE, not once per representation.
        // It used to return immediately on the consumed half, before either
        // heardRepeats, repeaterPublicKeys, or observedPathHex below ever
        // ran. That's fine for heardRepeats (a duplicate should not
        // increment it again), but a decoded echo never carries path bytes
        // at all — ChannelMessage only has a hop COUNT, not the per-hop
        // hashes needed to resolve a repeater's identity or path (see
        // correlatePath's header) — so the raw-log half of a pair is the
        // ONLY source of both repeaterPublicKeys and observedPathHex.
        // Whenever a repeater's decoded echo happened to arrive before its
        // raw-log counterpart, that raw-log event became "the consumed
        // half" and its identity/path was silently dropped, even though
        // the count still went up — MessageBubbleView's "Observed via" line
        // (driven by observedRepeaterPublicKeys) only ever showed the first
        // repeater a message crossed, never the rest of the path.
        let messageID = message.id
        let isPairedDuplicate: Bool
        switch source {
        case .rawLog:
            isPairedDuplicate = consumeRepeat(&echoRepeatsAwaitingRaw, for: messageID)
            if !isPairedDuplicate { rawRepeatsAwaitingEcho[messageID, default: 0] += 1 }
        case .decodedEcho:
            isPairedDuplicate = consumeRepeat(&rawRepeatsAwaitingEcho, for: messageID)
            if !isPairedDuplicate { echoRepeatsAwaitingRaw[messageID, default: 0] += 1 }
        }

        var changed = false
        if !isPairedDuplicate {
            message.heardRepeats += 1
            changed = true
        }
        // Capture the relay path on the first observation that carries hop
        // data — gives outgoing channel messages the same "View Path"
        // visibility incoming messages get from correlatePath. Applied
        // regardless of isPairedDuplicate, same reasoning as
        // repeaterPublicKeys below: only the raw-log half ever carries this.
        if message.pathHopsHex == nil, let path = observedPathHex {
            message.pathHopsHex = path
            changed = true
        }
        if !repeaterPublicKeys.isEmpty {
            let existingKeys = message.observedRepeaterPublicKeys
            let newKeys = repeaterPublicKeys.filter { !existingKeys.contains($0) }
            if !newKeys.isEmpty {
                message.observedRepeaterPublicKeysStorage = (existingKeys + newKeys).joined(separator: "\n")
                // observedRepeaterNamesStorage backs MessageDetailsView's
                // "Relayed by" row (see its doc comment: "resolved from the
                // paths of echoed copies") but nothing actually wrote to it
                // after a message was first created, so that row was always
                // empty. Resolve each newly observed key to its contact's
                // name here, alongside the key itself.
                let existingNames = message.observedRepeaterNames
                let newNames = newKeys.map {
                    fetchContact(exactHex: $0)?.advertisedName
                        ?? HeardNodeDirectory.shared.entry(forKeyHex: $0)?.name
                        ?? $0
                }
                message.observedRepeaterNamesStorage = (existingNames + newNames).joined(separator: "\n")
                changed = true
            }
        }

        guard changed else { return }
        persistIncoming()
        incomingStatusChanged()
    }

    private func consumeRepeat(_ pending: inout [UUID: Int], for messageID: UUID) -> Bool {
        guard let count = pending[messageID], count > 0 else { return false }
        if count == 1 {
            pending.removeValue(forKey: messageID)
        } else {
            pending[messageID] = count - 1
        }
        return true
    }

    /// Decrypts a raw group packet against configured channel keys and uses
    /// its sender timestamp plus text to associate a returned relay with the
    /// matching outbound message. The raw log is deliberately authoritative:
    /// the higher-level ChannelMessage event may also be emitted for the same
    /// radio packet, and counting there would double-count one repeater.
    private func recordObservedOutgoingChannelRepeat(from entry: ParsedRxLogData) -> Bool {
        let profileID = deviceProfileID
        // Only recent outgoing channel messages can match (the correlation
        // below requires the decrypted wire timestamp to equal ours within
        // `channelEchoTolerance`, and a relayed copy of a packet we sent in
        // the last few minutes is the only realistic case), so fetch that
        // slice instead of every message in the store on each RX-log packet.
        let earliest = Date.now.addingTimeInterval(-600)
        let messageDescriptor = FetchDescriptor<PersistedMessage>(
            predicate: #Predicate {
                $0.deviceProfileID == profileID && $0.isOutgoing == true
                    && $0.isDeletedLocally == false && $0.channelIndex != nil
                    && $0.senderTimestamp >= earliest
            },
            sortBy: [SortDescriptor(\.senderTimestamp, order: .reverse)]
        )
        guard let allMessages = try? modelContext.fetch(messageDescriptor), !allMessages.isEmpty else {
            return false
        }
        // Checked second: on a mesh this runs for every overheard group
        // packet, and usually nothing of ours was sent recently.
        let channelDescriptor = FetchDescriptor<PersistedChannel>(predicate: #Predicate {
            $0.deviceProfileID == profileID
        })
        guard let channels = try? modelContext.fetch(channelDescriptor), !channels.isEmpty else {
            return false
        }

        // Raw group packets may include a one-byte channel discriminator
        // before the MAC+ciphertext. Try both documented packet layouts; the
        // HMAC check makes an accidental match cryptographically implausible.
        let payloads = [entry.packetPayload, Data(entry.packetPayload.dropFirst())]
        for channel in channels {
            guard let secret = Data(hexString: channel.secretHex) else { continue }
            let channelIndex = channel.index
            for payload in payloads {
                guard case let .success(timestamp, _, text) = ChannelCrypto.decrypt(payload: payload, secret: secret) else {
                    continue
                }
                let sentAt = Date(timeIntervalSince1970: TimeInterval(timestamp))
                guard let outgoing = allMessages.first(where: { message in
                    message.deviceProfileID == profileID
                        && message.channelIndex == channelIndex
                        && message.isOutgoing
                        && !message.isDeletedLocally
                        && channelEchoBodies(text).contains(message.text)
                        && abs(message.senderTimestamp.timeIntervalSince(sentAt)) <= Self.channelEchoTolerance
                }) else {
                    continue
                }

                // Decode the relay's per-hop path from the RX log entry's
                // pathNodes bytes using the same hash-size logic as correlatePath,
                // so the outgoing message gains path visibility on first echo.
                let observedPathHex: String?
                if let decoded = decodePathLen(entry.pathLength), decoded.hashSize > 0,
                   !entry.pathNodes.isEmpty {
                    let hopHexes = stride(from: 0, to: entry.pathNodes.count, by: decoded.hashSize)
                        .compactMap { start -> String? in
                            guard start + decoded.hashSize <= entry.pathNodes.count else { return nil }
                            return Data(entry.pathNodes[start..<(start + decoded.hashSize)]).hexString
                        }
                    observedPathHex = hopHexes.isEmpty ? nil : hopHexes.joined(separator: ",")
                } else {
                    observedPathHex = nil
                }
                recordObservedOutgoingChannelRepeat(
                    outgoing,
                    source: .rawLog,
                    repeaterPublicKeys: observedRepeaterPublicKeys(from: entry),
                    observedPathHex: observedPathHex
                )
                return true
            }
        }
        return false
    }

    /// A relayed channel packet can carry the companion's presentation
    /// prefix (`Node name: message`) even though the locally stored outgoing
    /// row contains only what the user typed. Preserve an exact match first,
    /// then offer the text after the first prefix delimiter as the second
    /// candidate. Channel index plus the wire timestamp still make this a
    /// specific packet correlation, not a text-only delivery inference.
    private func channelEchoBodies(_ text: String) -> [String] {
        var candidates = [text]
        guard let body = ChannelTextPrefix.split(text)?.body else { return candidates }
        if !body.isEmpty, body != text {
            candidates.append(body)
        }
        return candidates
    }

    /// Resolve only repeater contacts from an echo's actual path. A hash that
    /// is not in local contacts is intentionally omitted: its identity is not
    /// known well enough to label it as a specific repeater.
    private func observedRepeaterIndex() -> RepeaterResolver.Index {
        let keys = contactKeyIndex?.repeaterKeys ?? []
        let directory = HeardNodeDirectory.shared
        if let cache = observedRepeaterIndexCache, cache.revision == directory.revision, cache.keyCount == keys.count {
            return cache.index
        }
        var candidates: [String: RepeaterResolver.Candidate] = [:]
        for entry in directory.entries.values {
            candidates[entry.publicKeyHex] = RepeaterResolver.Candidate(
                keyHex: entry.publicKeyHex, name: entry.name, typeRawValue: entry.typeRawValue,
                latitude: entry.latitude, longitude: entry.longitude, lastHeard: entry.lastHeard
            )
        }
        for key in keys.map({ $0.lowercased() }) where candidates[key] == nil {
            candidates[key] = RepeaterResolver.Candidate(
                keyHex: key, name: "", typeRawValue: ContactType.repeater.rawValue,
                latitude: nil, longitude: nil, lastHeard: .distantPast
            )
        }
        let index = RepeaterResolver.Index(Array(candidates.values))
        observedRepeaterIndexCache = (directory.revision, keys.count, index)
        return index
    }

    private func observedRepeaterPublicKeys(from entry: ParsedRxLogData) -> [String] {
        guard let decoded = decodePathLen(entry.pathLength), decoded.hashSize > 0 else { return [] }
        // Only key strings are needed here, so the cached index avoids
        // materializing every contact row for each RX-log packet. Unknown
        // hashes are the common case, so a miss must not trigger a rebuild.
        if contactKeyIndex == nil { rebuildContactKeyIndex() }
        let index = observedRepeaterIndex()

        let prefixes = stride(from: 0, to: entry.pathNodes.count, by: decoded.hashSize).compactMap { start -> String? in
            guard start + decoded.hashSize <= entry.pathNodes.count else { return nil }
            return Data(entry.pathNodes[start..<(start + decoded.hashSize)]).hexString
        }
        // RepeaterResolver picks among several matches (most recently heard,
        // as there's no position for the receiving node here) instead of
        // the first key that happened to match.
        var keys: [String] = []
        for hop in RepeaterResolver.resolve(prefixes, in: index, receiver: nil) {
            guard let key = hop.keyHex, !keys.contains(key) else { continue }
            keys.append(key)
        }
        return keys
    }

    private func handleIncomingImage(_ data: Data, channelIndex: UInt8, snr: Double) {
        guard ImageTransferService.validJPEG(data) else { return }
        let message = PersistedMessage(
            deviceProfileID: deviceProfileID,
            kind: .channel,
            channelIndex: channelIndex,
            text: "",
            senderTimestamp: .now,
            isOutgoing: false,
            deliveryStatus: .notApplicable,
            snr: snr,
            imageData: data
        )
        modelContext.insert(message)
        persistIncoming()
        incomingStatusChanged()
        let channel = channelRecord(channelIndex)
        let shouldNotifyForImage = notificationLevel(for: channel) == .all
        if suppressingForReconnect {
            if shouldNotifyForImage {
                suppressedMessageCount += 1
            }
            scheduleReconnectNotifDebounce()
        } else if shouldNotifyForImage && notificationsGloballyEnabled {
            if channel == nil {
                let profileID = deviceProfileID
                let index = channelIndex
                let summary = knownChannelsDebugSummary()
                messagingLogger.error("no PersistedChannel for profile \(profileID, privacy: .public) index \(index, privacy: .public) at notify time — falling back to \"Channel \(index, privacy: .public)\". \(summary, privacy: .public)")
            }
            NotificationManager.shared.postMessage(
                senderName: channel?.name ?? String(localized: "Channel \(channelIndex)"),
                text: String(localized: "📷 Photo"),
                info: MessageNotificationInfo(
                    deviceProfileID: deviceProfileID,
                    threadID: message.threadID,
                    peerPublicKeyHex: nil,
                    channelIndex: channelIndex
                ),
                sound: notificationSoundEnabled
            )
        }
    }

    // MARK: - Helpers

    /// Whether `text` mentions `name` under either community convention:
    /// bare "@Name" or the bracketed "@[Name]" that this app's own
    /// tap-to-tag and mention autocomplete compose (multi-word handles need
    /// the brackets). The old bare-only check meant a mention written BY
    /// SwiftMesh never triggered another SwiftMesh user's Mentions Only
    /// alert — "@[KF4VE]" does not contain "@KF4VE".
    static func textMentions(_ name: String, in text: String) -> Bool {
        let name = mentionComparable(name).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        let text = mentionComparable(text)
        guard !name.isEmpty else { return false }
        if text.localizedCaseInsensitiveContains("@[\(name)]") { return true }
        // Bare form must end at a word boundary: "@Bob" is not a mention
        // in "@Bobby".
        let pattern = "@" + NSRegularExpression.escapedPattern(for: name) + "(?![\\p{L}\\p{N}_])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// `text` without emoji presentation selectors (U+FE0E, U+FE0F), in
    /// composed form. "⚓️" and "⚓" look the same but differ by an invisible
    /// U+FE0F that one client adds and another doesn't, and Swift doesn't
    /// treat them as equal, so a node named "⚓️STS T096" never matched
    /// "@[⚓STS T096]" (reported live).
    static func mentionComparable(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.filter { $0.value != 0xFE0E && $0.value != 0xFE0F })
        return String(scalars).precomposedStringWithCanonicalMapping
    }

    private func findContact(byPrefixHex prefixHex: String) -> PersistedContact? {
        // Fast path: resolve the full key from the cached index, then fetch
        // just that one row. A hit that no longer fetches (deleted contact)
        // falls through to the rebuild below.
        if let index = contactKeyIndex,
           let hex = index.contactKeys.first(where: { $0.hasPrefix(prefixHex) }),
           let contact = fetchContact(exactHex: hex) {
            return contact
        }
        // Miss: the index may predate a newly added contact. Rebuild it with
        // one full fetch — the same cost as the pre-index implementation.
        let all = rebuildContactKeyIndex()
        return all.first { $0.publicKeyHex.hasPrefix(prefixHex) }
    }

    /// Fetches everything once, refreshes both key indexes, and returns the
    /// fetched rows so callers that need the models don't fetch twice.
    @discardableResult
    private func rebuildContactKeyIndex() -> [PersistedContact] {
        let profileID = deviceProfileID
        let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.deviceProfileID == profileID })
        guard let all = try? modelContext.fetch(descriptor) else {
            contactKeyIndex = nil
            return []
        }
        observedRepeaterIndexCache = nil
        contactKeyIndex = ContactKeyIndex(
            contactKeys: all.map(\.publicKeyHex),
            repeaterKeys: all.filter { $0.typeRawValue == ContactType.repeater.rawValue }.map(\.publicKeyHex)
        )
        return all
    }

    private func fetchContact(exactHex hex: String) -> PersistedContact? {
        let profileID = deviceProfileID
        var descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate {
            $0.deviceProfileID == profileID && $0.publicKeyHex == hex
        })
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first
    }

    private func peerNotificationLevel(_ peerHex: String) -> ConversationNotificationLevel {
        let recordID = "\(deviceProfileID):\(peerHex)"
        let descriptor = FetchDescriptor<MutedPeer>(predicate: #Predicate { $0.id == recordID })
        guard let record = try? modelContext.fetch(descriptor).first else { return .all }
        return ConversationNotificationLevel(rawValue: record.notificationLevelRawValue) ?? .mute
    }

    /// One fetch per incoming channel event — callers read both the
    /// notification level and display name off the same row instead of
    /// fetching the channel record twice.
    ///
    /// Matches on the `deviceProfileID`/`index` fields, same as every other
    /// channel-name lookup in the app (`ChatsListView`, `ChannelsManageView`,
    /// `GlobalSearchView`, `WatchConnectivityService`) — not on the derived
    /// `id` string this used to compare against. Confirmed live: watch
    /// alerts consistently showed "Channel N" instead of the real name even
    /// though the app's own UI showed it correctly for the same channel at
    /// the same time, which an `id`-string mismatch alone can't explain
    /// (a stale `id` would also break `ChannelsManageView`'s own `id`-based
    /// upsert match and produce visible duplicate rows, which wasn't
    /// reported). Switching to the same field match the rest of the app
    /// already relies on removes that whole class of mismatch regardless of
    /// its exact cause.
    private func channelRecord(_ index: UInt8) -> PersistedChannel? {
        let profileID = deviceProfileID
        var descriptor = FetchDescriptor<PersistedChannel>(
            predicate: #Predicate { $0.deviceProfileID == profileID && $0.index == index }
        )
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first
    }

    /// Diagnostic only, for the `channelRecord(_:)` miss log above — not
    /// every PersistedChannel for this profile ever gets logged, just a
    /// compact "what did this context actually see" snapshot, to tell
    /// apart "nothing synced for this profile at all" from "this one
    /// specific index is missing" without needing a second round-trip with
    /// the person reporting it.
    private func knownChannelsDebugSummary() -> String {
        let profileID = deviceProfileID
        let descriptor = FetchDescriptor<PersistedChannel>(
            predicate: #Predicate<PersistedChannel> { $0.deviceProfileID == profileID }
        )
        let known = (try? modelContext.fetch(descriptor)) ?? []
        if known.isEmpty { return "0 channels known for this profile at all." }
        let indices = known.map { "\($0.index):\($0.name)" }.sorted().joined(separator: ", ")
        return "\(known.count) channels known for this profile: \(indices)"
    }

    private func notificationLevel(for channel: PersistedChannel?) -> ConversationNotificationLevel {
        guard let channel else { return .all }
        if let level = ConversationNotificationLevel(rawValue: channel.notificationLevelRawValue) {
            return level
        }
        return channel.isMuted ? .mute : .all
    }

    private func resolveLinkPreview(for message: PersistedMessage) {
        // Received messages are only previewed on opt-in: fetching a link a
        // stranger posted reveals this device's IP and online time to them.
        if !message.isOutgoing, !UserDefaults.standard.bool(forKey: LinkPreviewFetcher.loadsReceivedPreviewsKey) {
            return
        }
        guard let url = LinkPreviewFetcher.firstURL(in: message.text) else { return }
        // A blocked or suspicious link is never fetched: the fetch itself
        // would tell whoever runs it that this device saw the message.
        guard LinkSafety.concerns(for: url).isEmpty else { return }
        let messageID = message.id
        Task { [weak self] in
            guard let preview = await LinkPreviewFetcher.fetch(url) else { return }
            guard let self else { return }
            let descriptor = FetchDescriptor<PersistedMessage>(predicate: #Predicate { $0.id == messageID })
            guard let stored = try? self.modelContext.fetch(descriptor).first else { return }
            stored.linkPreviewTitle = preview.title
            stored.linkPreviewURL = preview.url.absoluteString
            stored.linkPreviewImageURL = preview.imageURL?.absoluteString
            try? self.modelContext.save()
        }
    }
}
