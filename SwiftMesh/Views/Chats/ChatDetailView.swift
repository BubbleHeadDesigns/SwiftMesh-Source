//
//  ChatDetailView.swift
//  SwiftMesh
//

import SwiftUI
import SwiftData
import PhotosUI
import MeshCore
import os
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

private let chatKeyboardLogger = Logger(subsystem: "dev.swiftmesh.mesh", category: "ChatKeyboard")

/// One immutable opening decision per visit, in visible transcript order.
/// An empty query is still loading and must not consume the initial jump.
struct TranscriptOpening {
    enum Target: Equatable {
        case search(UUID), unread(UUID), latest(UUID)
    }

    let target: Target
    let unreadIDs: Set<UUID>

    @MainActor init?(_ messages: [PersistedMessage], searchID: UUID?) {
        guard let last = messages.last else { return nil }
        let unread = messages.compactMap { !$0.isOutgoing && !$0.isRead ? $0.id : nil }
        unreadIDs = Set(unread)
        if let searchID, messages.contains(where: { $0.id == searchID }) {
            target = .search(searchID)
        } else if let first = unread.first {
            target = .unread(first)
        } else {
            target = .latest(last.id)
        }
    }

    var dividerID: UUID? {
        if case let .unread(id) = target { return id }
        return nil
    }
}

extension Notification.Name {
    static let swiftMeshReadThroughEnd = Notification.Name("swiftMeshReadThroughEnd")
}

/// Visibility changes during a scroll should not rebuild the transcript.
/// Keep weak references to the qualifying rows. Flushing a small batch
/// should not materialize every message in a long SwiftData query.
@MainActor
final class TranscriptReadProgress {
    private struct Entry {
        weak var message: PersistedMessage?
    }
    private var pending: [UUID: Entry] = [:]

    nonisolated static func isVisible(row: CGRect, viewport: CGRect) -> Bool {
        guard row.height > 0, viewport.height > 0 else { return false }
        // A long bubble can be several times taller than the scroll view.
        let required = min(row.height, viewport.height) * 0.2
        return row.intersection(viewport).height >= required
    }

    private var jumpTarget: (id: UUID, deadline: ContinuousClock.Instant)?
    private var markerVisible = false

    func requestLatest(_ rows: [PersistedMessage], now: ContinuousClock.Instant = .now) {
        // Allow the scroll retry and subsequent layout, but never carry an
        // abandoned jump into an unrelated, much later geometry change.
        jumpTarget = rows.last.map { ($0.id, now.advanced(by: .seconds(2))) }
        reconciledEnd = false
    }

    func resetGesture() {
        jumpTarget = nil
        markerVisible = false
        userScrolling = false
        reconciledEnd = false
    }

    /// The end marker is inside the stack padding. It can be fully visible
    /// before an inset-adjusted offset reaches the last two points.
    func markerChanged(_ visible: Bool, rows: [PersistedMessage], active: Bool, fullTranscript: Bool) -> Bool {
        markerVisible = visible
        guard visible else { return false }
        return captureDuringScroll(rows, active: active, fullTranscript: fullTranscript)
    }

    private var userScrolling = false
    private var reconciledEnd = false

    // The jump button's 150-point threshold can still hide whole bubbles.
    // While dragging or coasting, crossing the end includes a rubber-band bounce.
    nonisolated static func reachedEnd(_ geometry: ScrollGeometry) -> Bool {
        geometry.containerSize.height > 0 && geometry.contentSize.height > 0 &&
        geometry.contentSize.height + geometry.contentInsets.bottom - geometry.bounds.maxY <= 2
    }

    func captureDuringScroll(_ rows: [PersistedMessage], active: Bool, fullTranscript: Bool) -> Bool {
        let requested = jumpTarget
        jumpTarget = nil
        if !userScrolling {
            guard let requested, requested.deadline > .now, rows.last?.id == requested.id else { return false }
        }
        return captureEndRows(rows, active: active, fullTranscript: fullTranscript)
    }

    private func captureEndRows(_ rows: [PersistedMessage], active: Bool, fullTranscript: Bool) -> Bool {
        guard active, fullTranscript else { return false }
        // Geometry, deceleration and idle can all report the same crossing.
        // Later arrivals need their own visibility check or a new gesture.
        if reconciledEnd { return !pending.isEmpty }
        reconciledEnd = true
        for row in rows where !row.isKeywordFiltered && !row.isRead {
            _ = capture(row, positioned: true, active: true)
        }
        // A visibility timer may already have queued every remaining row.
        return !pending.isEmpty
    }

    func captureAtEnd(_ rows: [PersistedMessage], from old: ScrollPhase, to phase: ScrollPhase,
                      geometry: ScrollGeometry, active: Bool, fullTranscript: Bool) -> Bool {
        if phase == .tracking || phase == .interacting {
            reconciledEnd = false
            jumpTarget = nil
        }
        userScrolling = phase == .interacting || phase == .decelerating
        defer { if !userScrolling { reconciledEnd = false } }
        if phase == .idle, let target = jumpTarget {
            guard active, fullTranscript, rows.last?.id == target.id, target.deadline > .now else {
                jumpTarget = nil
                return false
            }
            // A first animation can finish short of the bottom. Keep the
            // request until the marker or geometry confirms arrival.
            guard markerVisible || Self.reachedEnd(geometry) else { return false }
            return captureDuringScroll(rows, active: active, fullTranscript: fullTranscript)
        }
        guard old == .interacting || old == .decelerating else { return false }
        if markerVisible && (userScrolling || phase == .idle) {
            return captureEndRows(rows, active: active, fullTranscript: fullTranscript)
        }
        guard Self.reachedEnd(geometry) else { return false }
        if userScrolling { return captureDuringScroll(rows, active: active, fullTranscript: fullTranscript) }
        guard phase == .idle,
              abs(geometry.contentSize.height + geometry.contentInsets.bottom - geometry.bounds.maxY) <= 2 else { return false }
        return captureEndRows(rows, active: active, fullTranscript: fullTranscript)
    }

    func capture(_ message: PersistedMessage, positioned: Bool, active: Bool) -> Bool {
        guard positioned, active, message.modelContext != nil, !message.isDeleted,
              !message.isDeletedLocally, !message.isOutgoing, !message.isRead else { return false }
        let id = message.id
        guard pending[id]?.message !== message else { return false }
        pending[id] = Entry(message: message)
        return true
    }

    func markRead(in context: ModelContext, profile: String, threadID: String,
                  save: (ModelContext) throws -> Void = { try $0.save() }) throws -> Bool {
        guard !pending.isEmpty else { return false }
        var changed: [PersistedMessage] = []
        for (id, entry) in pending {
            // A row may be deleted, moved or read elsewhere during the delay.
            guard let message = entry.message, message.modelContext === context, !message.isDeleted,
                  message.id == id, !message.isDeletedLocally, !message.isOutgoing, !message.isRead,
                  message.deviceProfileID == profile, message.threadID == threadID else { continue }
            message.isRead = true
            changed.append(message)
        }
        if !changed.isEmpty {
            do {
                try save(context)
            } catch {
                // A context rollback would discard unrelated edits. Restore only
                // this batch and keep its weak entries for revalidation on retry.
                for row in changed where row.modelContext === context && !row.isDeleted {
                    row.isRead = false
                }
                throw error
            }
        }
        pending.removeAll(keepingCapacity: true)
        return !changed.isEmpty
    }
}

/// Scope the timer to the row. Leaving the viewport or the active scene
/// cancels the wait even if SwiftUI keeps the lazy row alive offscreen.
private struct TranscriptReadVisibility: ViewModifier {
    let id: UUID
    let enabled: Bool
    let atEnd: Bool
    let onRead: (UUID, Bool) -> Void
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Bool.self) { geometry in
                guard let viewport = geometry.bounds(of: .scrollView(axis: .vertical)) else { return false }
                return TranscriptReadProgress.isVisible(
                    row: CGRect(origin: .zero, size: geometry.size), viewport: viewport)
            } action: { visible = $0 }
            // Short unread sections can already fit when positioning finishes.
            // There may never be a drag, a jump or a second marker transition.
            .onChange(of: enabled && visible && atEnd ? id : nil, initial: true) { _, ready in
                if let ready { onRead(ready, true) }
            }
            .task(id: enabled && visible && !atEnd ? id : nil) {
                guard enabled, visible, !atEnd else { return }
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
                if !Task.isCancelled { onRead(id, false) }
            }
    }
}

/// Page by local receipt time. Mesh senders can have skewed clocks and
/// restored rows can share a timestamp, so break ties by persistent UUID.
struct TranscriptHistory {
    struct Cursor {
        let date: Date
        let id: UUID

        init(_ row: PersistedMessage) {
            date = row.receivedAt
            id = row.id
        }
    }

    struct Window {
        var first: Cursor?
        var includeHidden = false
        static let all = Window(first: nil, includeHidden: true)
        static let allVisible = Window(first: nil)
    }

    static let pageSize = 100
    private let scope: Predicate<PersistedMessage>
    private let oldestFirst = [SortDescriptor(\PersistedMessage.receivedAt), SortDescriptor(\PersistedMessage.id, order: .reverse)]

    init(profileID: String, thread: ChatThread) {
        switch thread {
        case let .channel(channel):
            let index = channel.index
            scope = #Predicate {
                $0.deviceProfileID == profileID && !$0.isDeletedLocally && $0.channelIndex == index
            }
        case let .direct(_, hex), let .room(_, hex):
            let kind: String
            if case .room = thread { kind = MessageKind.room.rawValue }
            else { kind = MessageKind.direct.rawValue }
            scope = #Predicate {
                $0.deviceProfileID == profileID && !$0.isDeletedLocally && $0.kindRawValue == kind && $0.peerPublicKeyHex == hex
            }
        }
    }

    var hidden: FetchDescriptor<PersistedMessage> {
        let scope = scope
        var query = FetchDescriptor<PersistedMessage>(predicate: #Predicate { scope.evaluate($0) && $0.isKeywordFiltered })
        query.fetchLimit = 1
        return query
    }

    /// Keep the lower bound fixed across live arrivals. A rolling fetch
    /// limit would evict rows while someone was reading them.
    func transcript(_ window: Window) -> FetchDescriptor<PersistedMessage> {
        let scope = scope
        if window.includeHidden { return FetchDescriptor(predicate: scope, sortBy: oldestFirst) }
        guard let first = window.first else {
            return FetchDescriptor(predicate: #Predicate { scope.evaluate($0) && !$0.isKeywordFiltered }, sortBy: oldestFirst)
        }
        let date = first.date, id = first.id
        return FetchDescriptor(predicate: #Predicate {
            scope.evaluate($0) && !$0.isKeywordFiltered &&
            ($0.receivedAt > date || ($0.receivedAt == date && $0.id <= id))
        }, sortBy: oldestFirst)
    }

    func page(in context: ModelContext, before: Cursor? = nil, searchID: UUID? = nil) throws -> Window {
        let scope = scope
        let visible = #Predicate<PersistedMessage> { scope.evaluate($0) && !$0.isKeywordFiltered }
        var query = FetchDescriptor(predicate: visible, sortBy: [
            SortDescriptor(\PersistedMessage.receivedAt, order: .reverse), SortDescriptor(\PersistedMessage.id)
        ])
        if let before {
            let date = before.date, id = before.id
            query.predicate = #Predicate {
                visible.evaluate($0) && ($0.receivedAt < date || ($0.receivedAt == date && $0.id > id))
            }
        }
        query.fetchLimit = Self.pageSize + 1
        let rows = try context.fetch(query)
        guard rows.count > Self.pageSize else { return .allVisible }
        var first = Cursor(rows[Self.pageSize - 1])
        if before == nil {
            // The opening snapshot must contain every visible unread row
            // even when global search takes priority over the divider.
            let date = first.date, id = first.id
            let needed: Predicate<PersistedMessage>
            if let searchID {
                needed = #Predicate { (!$0.isOutgoing && !$0.isRead) || $0.id == searchID }
            } else {
                needed = #Predicate { !$0.isOutgoing && !$0.isRead }
            }
            var required = FetchDescriptor<PersistedMessage>(predicate: #Predicate {
                visible.evaluate($0) && needed.evaluate($0)
            }, sortBy: oldestFirst)
            required.fetchLimit = 1
            if let row = try context.fetch(required).first,
               row.receivedAt < date || (row.receivedAt == date && row.id > id) {
                first = Cursor(row)
                var earlier = FetchDescriptor(predicate: visible, sortBy: oldestFirst)
                earlier.fetchLimit = 1
                if try context.fetch(earlier).first?.id == first.id { return .allVisible }
            }
        }
        return Window(first: first)
    }
}

struct ChatDetailView: View {
    let connection: DeviceConnection
    let services: DeviceServices
    let thread: ChatThread
    var showsDismissButton = false
    var scrollToMessageID: UUID?

    private struct Visit: Hashable {
        let profile: String
        let thread: String
        let target: UUID?
    }

    var body: some View {
        Loader(chat: self)
            .id(Visit(profile: connection.profileID, thread: thread.threadID, target: scrollToMessageID))
    }

    private struct Loader: View {
        let chat: ChatDetailView
        @Environment(\.modelContext) private var context
        @State private var window: TranscriptHistory.Window?

        var body: some View {
            if let current = window {
                ConversationTranscript(chat: chat, window: current) { window = $0 }
            } else {
                ProgressView().task {
                    let history = TranscriptHistory(profileID: chat.connection.profileID, thread: chat.thread)
                    window = (try? history.page(in: context, searchID: chat.scrollToMessageID)) ?? .allVisible
                }
            }
        }
    }

    static func leadingCallsign(in text: String) -> String? {
        ConversationTranscript.leadingCallsign(in: text)
    }
}

private struct ConversationTranscript: View {
    let history: TranscriptHistory
    let window: TranscriptHistory.Window
    let updateWindow: (TranscriptHistory.Window) -> Void
    @Query private var hiddenMessages: [PersistedMessage]
    @State private var prependAnchor: UUID?

    private struct Tail: Equatable {
        let count: Int
        let id: UUID?
    }

    let connection: DeviceConnection
    let services: DeviceServices
    let thread: ChatThread
    /// Desktop conversation details are embedded in the chats split view.
    /// A sheet-only caller can opt back into a dismiss button.
    var showsDismissButton = false
    /// Set by GlobalSearchView so tapping a cross-conversation search result
    /// doesn't just open the right thread at its normal default position
    /// (bottom, or the unread divider) — it scrolls straight to and
    /// highlights the actual matched message, the same way an in-chat
    /// search jump does.
    var scrollToMessageID: UUID? = nil

    @Query private var messages: [PersistedMessage]
    @Query private var allContacts: [PersistedContact]
    @Query private var scheduledMessages: [ScheduledMessage]
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.isInDetailColumn) private var isInDetailColumn
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private let actionToast = ActionToastCenter.shared

    @State private var isSending = false
    @State private var pathMessage: PersistedMessage?
    @State private var detailsMessage: PersistedMessage?
    @State private var hasPositionedInitialMessages = false
    /// True when the scroll view is at (or near) its bottom edge.
    /// Written ONLY by onScrollGeometryChange. That observer reports only
    /// when its value changes, so any other code setting this flag (after a
    /// tap, a new message, the keyboard, the first open) left it out of
    /// step with the real position with nothing to correct it: the
    /// jump-to-latest arrow vanished while still up in the history, or
    /// as soon as it was tapped even when the scroll fell short (reported
    /// live). Code that scrolls just scrolls; the geometry says where it
    /// landed.
    @State private var isAtScrollBottom = true
    @State private var isBrowsingTranscript = false
    // Keep both the divider and Catch Me Up stable after the deferred read save.
    @State private var opening: TranscriptOpening?
    private var unreadSnapshotIDs: Set<UUID> { opening?.unreadIDs ?? [] }
    /// IDs of ChannelSenderWatch rows for this device, loaded once so each
    /// message's context menu (built with its row) doesn't query the store.
    @State private var watchedSenderIDs: Set<String>?
    @State private var showingRoomAdmin = false
    @State private var forwardingMessage: PersistedMessage?
    @State private var selectingTextMessage: PersistedMessage?
    @State private var verifyingMessage: PersistedMessage?
    /// A tapped link LinkSafety has concerns about, held for confirmation.
    @State private var linkPendingConfirmation: URL?
    @Environment(\.openURL) private var systemOpenURL
    @State private var exportedTextURL: URL?
    @State private var exportedPDFURL: URL?
    @State private var catchMeUpResult: CatchUpDigest?
    @State private var catchUpSource: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var composerDraftRequest: String?
    @State private var composerMentionRequest: String?
    @Environment(\.scenePhase) private var scenePhase
    @State private var endMarkerVisible = false
    @State private var endSaveQueued = false
    @State private var readProgress = TranscriptReadProgress()
    @State private var storageVisit = UUID()
    @State private var readPersistenceTask: Task<Void, Never>?
    @State private var readSaveFailed = false
    @State private var pendingOutgoingMessages: [PersistedMessage] = []
    /// Reverse-geocoded "City, ST" for the connected node's own GPS
    /// position, included in ACK message drafts below. Resolved once per
    /// (rounded) coordinate via `locationTaskKey` rather than per draft tap
    /// — geocoding is a network round trip, and the node's own location
    /// rarely changes mid-conversation.
    @State private var connectedNodeLocationLabel: String?
    @AppStorage(QuickReplyOptions.includeLocationKey) private var quickReplyIncludeLocation = true
    @AppStorage(QuickReplyOptions.includeSignalKey) private var quickReplyIncludeSignal = true
    @AppStorage(QuickReplyOptions.includeHopsKey) private var quickReplyIncludeHops = true
    @AppStorage(QuickReplyOptions.includeTimeKey) private var quickReplyIncludeTime = true
    @AppStorage(QuickReplyOptions.locationLabelKey) private var quickReplyLocationLabel = ""
    @AppStorage("showPathUnderMessages") private var showPathUnderMessages = false
    /// Settings > Chats > "Always Auto-Scroll to New Messages" — user
    /// request for an explicit override of the default "only scroll if
    /// already at the bottom" courtesy below, for anyone who'd rather
    /// always follow the live conversation than be left to notice the
    /// jump-to-latest arrow.
    @AppStorage("alwaysAutoScrollToLatest") private var alwaysAutoScrollToLatest = false
    /// In-conversation search — deliberately a plain manual TextField, not
    /// `.searchable(_:)`. That modifier hooks into the enclosing
    /// NavigationStack's own toolbar/preference machinery, and this view is
    /// already presented as a sheet (containing its own NavigationStack) in
    /// several contexts — confirmed live elsewhere in this app that
    /// `.searchable(_:)` at a similar nesting depth freezes the app solid
    /// (see UserGuideView's own fix and its doc comment for the full
    /// incident). GlobalSearchView can use `.searchable(_:)` because it
    /// owns its sheet's root NavigationStack; this view can't assume that.
    @State private var isSearchingInChat = false
    @State private var showWeatherPostsOnly = false
    @State private var showKeywordFilteredMessages = false
    @State private var showingScheduledMessages = false
    @State private var chatSearchText = ""
    @State private var chatSearchMatchIndex = 0
    @FocusState private var chatSearchFieldFocused: Bool
    /// Briefly tints the matched bubble after a search jump so the user can
    /// actually find it among possibly-many similar-looking rows; cleared
    /// automatically a moment later.
    @State private var highlightedMessageID: UUID?
    @State private var highlightClearTask: Task<Void, Never>?
    /// Scales the jump-to-latest icon with Dynamic Type instead of a fixed
    /// 42pt — a plain .font(.system(size: 42)) never grows for users on a
    /// larger accessibility text size.
    @ScaledMetric(relativeTo: .largeTitle) private var jumpToLatestIconSize: CGFloat = 42

    init(chat: ChatDetailView, window: TranscriptHistory.Window, updateWindow: @escaping (TranscriptHistory.Window) -> Void) {
        connection = chat.connection
        services = chat.services
        thread = chat.thread
        scrollToMessageID = chat.scrollToMessageID
        showsDismissButton = chat.showsDismissButton
        self.window = window
        self.updateWindow = updateWindow
        let profileID = chat.connection.profileID
        let history = TranscriptHistory(profileID: profileID, thread: chat.thread)
        self.history = history
        _messages = Query(history.transcript(window))
        _hiddenMessages = Query(history.hidden)
        _allContacts = Query(filter: #Predicate<PersistedContact> { $0.deviceProfileID == profileID })
        let threadID = thread.threadID
        _scheduledMessages = Query(
            filter: #Predicate<ScheduledMessage> { $0.deviceProfileID == profileID && $0.threadID == threadID },
            sort: \ScheduledMessage.scheduledAt
        )
    }

    private var threadMessages: [PersistedMessage] { mergedMessages(messages) }

    private func mergedMessages(_ messages: [PersistedMessage]) -> [PersistedMessage] {
        guard !pendingOutgoingMessages.isEmpty else { return messages }
        let persistedIDs = Set(messages.map(\.id))
        // The query already hides locally deleted rows; the optimistic copy
        // must too, or deleting a just-sent message made it reappear (as the
        // "not yet in the query" fallback) until the chat was reopened.
        let optimisticMessages = pendingOutgoingMessages.filter { !persistedIDs.contains($0.id) && !$0.isDeletedLocally }
        guard !optimisticMessages.isEmpty else { return messages }
        return (messages + optimisticMessages).sorted { $0.receivedAt < $1.receivedAt }
    }

    /// One transcript row: the bubble plus (for the snapshot first-unread
    /// message) the "New Messages" divider inside the same identity unit, so
    /// the initial scroll-to-unread (anchor: .top) lands with the divider
    /// visible above the first new bubble. Extracted from the ForEach body
    /// to keep the transcript expression within type-checker budget.
    @ViewBuilder
    private func transcriptRow(index: Int, message: PersistedMessage, in displayedMessages: [PersistedMessage], hopIndex: RepeaterResolver.Index?, contactsByName: [String: PersistedContact]) -> some View {
        let startsGroup = startsMessageGroup(at: index, in: displayedMessages)
        let endsGroup = endsMessageGroup(at: index, in: displayedMessages)
        // The last bubble can finish its normal visibility dwell before the
        // bottom marker arrives. Promote that save so the badge refresh cannot
        // be lost when the later marker finds nothing left to persist.
        let refreshOnRead = index == displayedMessages.count - 1 && !isSearchingInChat
            && scrollToMessageID == nil && !showWeatherPostsOnly && !message.isKeywordFiltered
        VStack(alignment: .leading, spacing: 8) {
            if message.id == opening?.dividerID {
                NewMessagesDivider()
            }
            MessageBubbleView(
                message: message,
                senderName: senderName(for: message),
                peerMedia: services.messaging.peerMedia,
                mediaRadio: connection.selfInfo,
                reactionPreview: MeshReaction.preview(for: message, preceding: displayedMessages.prefix(index),
                                                      ownName: connection.selfInfo?.name ?? connection.displayName),
                resolvedPathSummary: hopIndex.flatMap { pathSummary(for: message, index: $0) },
                onRetry: message.isOutgoing ? { resend(message) } : nil,
                avatar: isGroupThread ? avatar(for: message, contactsByName: contactsByName) : nil,
                showsAvatarSlot: isGroupThread,
                showsAvatar: endsGroup,
                showsSenderName: startsGroup
            )
            .frame(maxWidth: .infinity, alignment: message.isOutgoing ? .trailing : .leading)
            .contentShape(Rectangle())
            .contextMenu {
                messageContextMenu(for: message)
            }
        }
        .modifier(TranscriptReadVisibility(id: message.id,
            enabled: hasPositionedInitialMessages && scenePhase == .active && !message.isOutgoing && !message.isRead,
            atEnd: endMarkerVisible && !isSearchingInChat && scrollToMessageID == nil
                && !showWeatherPostsOnly && !message.isKeywordFiltered,
            onRead: { [weak message] id, atEnd in
                guard let message, message.modelContext != nil, !message.isDeleted, message.id == id else { return }
                scheduleVisibleRead(message, atEnd: atEnd || refreshOnRead)
            }))
        .id(message.id)
        .padding(.top, startsGroup ? 10 : 0)
        .padding(.horizontal, 6).padding(.vertical, message.id == highlightedMessageID ? 4 : 0)
        .background(
            message.id == highlightedMessageID ? Color.accentColor.opacity(0.18) : Color.clear,
            in: RoundedRectangle(cornerRadius: 10)
        )
        .animation(.easeInOut(duration: 0.3), value: highlightedMessageID)
    }

    /// Channels and rooms have several senders, so they get avatars.
    private var isGroupThread: Bool {
        switch thread {
        case .channel, .room: true
        case .direct: false
        }
    }

    /// Who wrote a message, for grouping: a channel post's claimed "Name:",
    /// a room post's author key prefix, or simply "them" in a direct chat.
    private func senderKey(for message: PersistedMessage) -> String {
        if message.isOutgoing { return "me" }
        switch thread {
        case .channel: return Self.leadingCallsign(in: message.text)?.lowercased() ?? "?"
        case .room: return message.roomAuthorPrefixHex ?? "?"
        case .direct: return "them"
        }
    }

    /// Consecutive messages from one sender within five minutes form a
    /// run: one name label at the top, one avatar at the bottom, and
    /// tighter spacing in between.
    private func isSameRun(_ earlier: PersistedMessage, _ later: PersistedMessage) -> Bool {
        MessageDisplayUtils.isSameRun(earlierSenderKey: senderKey(for: earlier), laterSenderKey: senderKey(for: later),
                                      earlierReceivedAt: earlier.receivedAt, laterReceivedAt: later.receivedAt)
    }

    private func startsMessageGroup(at index: Int, in messages: [PersistedMessage]) -> Bool {
        guard index > 0 else { return true }
        return !isSameRun(messages[index - 1], messages[index])
    }

    private func endsMessageGroup(at index: Int, in messages: [PersistedMessage]) -> Bool {
        guard index + 1 < messages.count else { return true }
        return !isSameRun(messages[index], messages[index + 1])
    }

    private func avatar(for message: PersistedMessage, contactsByName: [String: PersistedContact]) -> MessageAvatar? {
        guard !message.isOutgoing else { return nil }
        switch thread {
        case .channel:
            guard let name = Self.leadingCallsign(in: message.text) else { return nil }
            if let contact = contactsByName[name.lowercased()] { return .contact(contact) }
            return .initials(name)
        case .room:
            return .initials(detailsSenderName(for: message))
        case .direct:
            return nil
        }
    }

    // MARK: - In-conversation search

    private func chatSearchMatches(in displayedMessages: [PersistedMessage]) -> [PersistedMessage] {
        let trimmed = chatSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return displayedMessages.filter { $0.text.localizedCaseInsensitiveContains(trimmed) }
    }

    private func chatSearchBar(displayedMessages: [PersistedMessage], proxy: ScrollViewProxy) -> some View {
        let matches = chatSearchMatches(in: displayedMessages)
        return HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search this conversation", text: $chatSearchText)
                .focused($chatSearchFieldFocused)
                .textFieldStyle(.plain)
                .onChange(of: chatSearchText) { _, _ in
                    // A fresh search jumps straight to its most recent
                    // (last, chronologically) match — the one someone
                    // mid-conversation is usually looking for — rather than
                    // making them page in from the very start every time.
                    let freshMatches = chatSearchMatches(in: displayedMessages)
                    chatSearchMatchIndex = max(0, freshMatches.count - 1)
                    if let target = freshMatches.last {
                        jumpToMatch(target, proxy: proxy)
                    } else {
                        clearHighlight()
                    }
                }
                .onSubmit { stepMatch(by: -1, in: matches, proxy: proxy) }
            if !matches.isEmpty {
                Text("\(chatSearchMatchIndex + 1)/\(matches.count)")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Button { stepMatch(by: -1, in: matches, proxy: proxy) } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.plain)
                .disabled(matches.count < 2)
                Button { stepMatch(by: 1, in: matches, proxy: proxy) } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.plain)
                .disabled(matches.count < 2)
            } else if !chatSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("No matches").font(.caption).foregroundStyle(.secondary)
            }
            Button {
                withAnimation {
                    isSearchingInChat = false
                    chatSearchText = ""
                }
                clearHighlight()
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close search")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func stepMatch(by delta: Int, in matches: [PersistedMessage], proxy: ScrollViewProxy) {
        guard !matches.isEmpty else { return }
        chatSearchMatchIndex = (chatSearchMatchIndex + delta + matches.count) % matches.count
        jumpToMatch(matches[chatSearchMatchIndex], proxy: proxy)
    }

    private func jumpToMatch(_ message: PersistedMessage, proxy: ScrollViewProxy) {
        withAnimation { proxy.scrollTo(message.id, anchor: .center) }
        highlightClearTask?.cancel()
        highlightedMessageID = message.id
        highlightClearTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            highlightedMessageID = nil
        }
    }

    private func clearHighlight() {
        highlightClearTask?.cancel()
        highlightedMessageID = nil
    }

    var body: some View {
        #if os(macOS)
        if showsDismissButton {
            NavigationStack {
                content
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    }
            }
            // Sheet presentation covers RootView's toast overlay.
            .safeAreaInset(edge: .top, spacing: 0) { SyncProgressBanner(connection: connection) }
            .actionToastSurface()
            .frame(minWidth: 420, minHeight: 480)
        } else {
            content
        }
        #else
        // Presented as a sheet from ChatsListView wherever
        // PlatformIdiom.wantsSidebarStyle is true (macOS, and sidebar-style
        // iPad) — see PlatformIdiom.swift and ChatsListView's platform
        // split. Pushing via NavigationStack reliably failed to activate
        // there. Wrapped in its own NavigationStack so it still gets a
        // title bar and a way to dismiss, matching every other sheet in
        // the app.
        if isInDetailColumn {
            // A column of the three-column layout (WorkspaceDetailPanes),
            // which supplies the navigation stack.
            content
        } else if PlatformIdiom.wantsSidebarStyle(horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass) {
            NavigationStack {
                content
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    }
            }
            // Sheet presentation covers RootView's toast overlay.
            .safeAreaInset(edge: .top, spacing: 0) { SyncProgressBanner(connection: connection) }
            .actionToastSurface()
            #if os(macOS)
            // See DeviceScannerView: a sheet with no explicit size can
            // render with ~zero height on macOS instead of sizing itself
            // sensibly. iOS/iPadOS sheets size themselves fine without
            // this.
            .frame(minWidth: 420, minHeight: 480)
            #endif
        } else {
            // iPhone: pushed via NavigationStack from ChatsListView, which
            // gets the normal back-swipe/back-button chrome for free.
            content
        }
        #endif
    }

    private var content: some View {
        let visibleMessages = showKeywordFilteredMessages ? threadMessages : threadMessages.filter { !$0.isKeywordFiltered }
        let displayedMessages = showWeatherPostsOnly
            // Incoming channel text starts with "Name: "; match only the
            // body so a sender called "N0C" or "Base 2F" isn't a weather post.
            ? visibleMessages.filter {
                WeatherPostDetector.isWeatherPost($0.channelIndex != nil && !$0.isOutgoing ? ChannelTextPrefix.body(of: $0.text) : $0.text)
            }
            : visibleMessages
        // Built once per body pass rather than per bubble: building it
        // walks every contact, which made each row cost several ms while
        // scrolling (Time Profiler, Nov 2026).
        let hopIndex = showPathUnderMessages ? RepeaterIndexCache.shared.index(for: allContacts) : nil
        // Same reason: built once per pass, used for channel senders' avatars.
        let contactsByName: [String: PersistedContact] = {
            guard case .channel = thread else { return [:] }
            return Dictionary(allContacts.map { ($0.advertisedName.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        }()

        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    if readSaveFailed {
                        HStack {
                            Label("Couldn’t save read status.", systemImage: "exclamationmark.triangle")
                            Spacer()
                            Button("Retry") { flushVisibleReads() }
                        }
                        .font(.callout)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                        Divider()
                    }
                    if isSearchingInChat {
                        chatSearchBar(displayedMessages: displayedMessages, proxy: proxy)
                        Divider()
                    }
                ZStack(alignment: .bottomTrailing) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            if let first = window.first {
                                Button("Load earlier messages", systemImage: "chevron.up") {
                                    prependAnchor = displayedMessages.first?.id
                                    updateWindow((try? history.page(in: modelContext, before: first)) ?? .allVisible)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                            }
                            // Identity must be the message id, not the index:
                            // index identity makes an insert look like "every
                            // row after N changed", which defeats lazy reuse,
                            // resets per-bubble @State (translation, highlight
                            // cache), and breaks append animations.
                            ForEach(displayedMessages.indices.lazy.map { (offset: $0, element: displayedMessages[$0]) }, id: \.element.id) { index, message in
                                transcriptRow(index: index, message: message, in: displayedMessages, hopIndex: hopIndex, contactsByName: contactsByName)
                            }
                            // The very end of the transcript, past the last
                            // bubble's footer and padding, for jump-to-latest.
                            Color.clear
                                .frame(height: 1)
                                .onScrollVisibilityChange(threshold: 0.5) { visible in
                                    endMarkerVisible = visible
                                    if readProgress.markerChanged(visible, rows: displayedMessages,
                                        active: scenePhase == .active && hasPositionedInitialMessages,
                                        fullTranscript: !isSearchingInChat && scrollToMessageID == nil && !showWeatherPostsOnly) {
                                        flushVisibleReads(atEnd: true)
                                    }
                                }
                                .id(Self.transcriptBottomID)
                        }
                        .scrollTargetLayout()
                        .padding()
                    }
                    #if os(iOS)
                    .scrollDismissesKeyboard(.interactively)
                    #endif
                    .onChange(of: scenePhase) { _, phase in
                        if phase != .active {
                            readProgress.resetGesture()
                            flushVisibleReads()
                        }
                    }
                    // Drives the jump-to-latest button from real scroll
                    // geometry. A lazy-stack sentinel with onAppear/onDisappear
                    // did this before, but toggling the button changed the
                    // hosting view's minimum size, which re-ran the macOS
                    // split view's constraint pass, which re-windowed the lazy
                    // stack and re-fired the sentinel — an Update Constraints
                    // storm AppKit terminates with NSGenericException. This
                    // action only fires when the computed value changes, so it
                    // cannot oscillate within a layout pass.
                    // Arrow proximity tolerates a partial row. Read completion below
                    // still requires the end marker or precise geometry.
                    .tracksBottomProximity(isAtBottom: $isAtScrollBottom)
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        TranscriptReadProgress.reachedEnd(geometry)
                    } action: { _, atEnd in
                        if atEnd, readProgress.captureDuringScroll(displayedMessages,
                            active: scenePhase == .active && hasPositionedInitialMessages,
                            fullTranscript: !isSearchingInChat && scrollToMessageID == nil && !showWeatherPostsOnly) {
                            flushVisibleReads(atEnd: true)
                        }
                    }
                    .onScrollPhaseChange { old, phase, context in
                        if readProgress.captureAtEnd(displayedMessages, from: old, to: phase,
                            geometry: context.geometry, active: scenePhase == .active && hasPositionedInitialMessages,
                            fullTranscript: !isSearchingInChat && scrollToMessageID == nil && !showWeatherPostsOnly) {
                            flushVisibleReads(atEnd: true)
                        }
                        if phase == .tracking || phase == .interacting {
                            hasPositionedInitialMessages = true
                        }
                        isBrowsingTranscript = phase == .tracking || phase == .interacting || phase == .decelerating
                    }
                    // Pull to refresh fetches anything still queued on the node.
                    .refreshable {
                        await connection.currentSession?.requestMessageDrain()
                    }
                    .onChange(of: displayedMessages.first?.id) { _, _ in
                        guard let anchor = prependAnchor else { return }
                        prependAnchor = nil
                        proxy.scrollTo(anchor, anchor: .top)
                    }
                    .onChange(of: Tail(count: displayedMessages.count, id: displayedMessages.last?.id)) { old, new in
                        guard old.id != new.id else { return }
                        let oldCount = old.count, newCount = new.count
                        guard newCount > oldCount, hasPositionedInitialMessages,
                              alwaysAutoScrollToLatest || (isAtScrollBottom && !isBrowsingTranscript)
                        else { return }
                        // A reconnect can append faster than a scroll animation can finish.
                        // The bottom marker already exists before the new row is measured.
                        proxy.scrollTo(Self.transcriptBottomID, anchor: .bottom)
                    }

                    if hasPositionedInitialMessages && !isAtScrollBottom {
                        Button {
                            readProgress.requestLatest(displayedMessages)
                            scrollToLatest(proxy)
                        } label: {
                            if #available(iOS 26, macOS 26, *) {
                                // A glass circle, like the system's own
                                // floating buttons.
                                Image(systemName: "arrow.down")
                                    .font(.system(size: jumpToLatestIconSize * 0.45, weight: .semibold))
                                    .foregroundStyle(.tint)
                                    .frame(width: jumpToLatestIconSize, height: jumpToLatestIconSize)
                                    .glassBackground(in: Circle(), interactive: true)
                            } else {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.system(size: jumpToLatestIconSize))
                                    .symbolRenderingMode(.hierarchical)
                            }
                        }
                        .buttonStyle(.plain)
                        .padding(20)
                        .accessibilityLabel("Jump to latest message")
                    }
                }
                .sheet(item: $catchMeUpResult, onDismiss: {
                    guard let id = catchUpSource else { return }
                    catchUpSource = nil
                    guard let row = displayedMessages.first(where: { $0.id == id }),
                          CatchUpDigest.eligible(row, profile: connection.profileID, thread: thread.threadID,
                                                 unread: unreadSnapshotIDs) else {
                        actionToast.show("Original message unavailable.")
                        return
                    }
                    jumpToMatch(row, proxy: proxy)
                }) { digest in
                    CatchMeUpView(digest: digest) { catchUpSource = $0 }
                }
                .onChange(of: displayedMessages.isEmpty, initial: true) { _, empty in
                    guard !empty, opening == nil else { return }
                    opening = TranscriptOpening(displayedMessages, searchID: scrollToMessageID)
                }
                // Run in the updated hierarchy that already contains the divider.
                // An append during navigation must not restart this task or trigger
                // the normal jump-to-latest handler before the first layout settles.
                .task(id: opening?.target) {
                    guard let opening, !hasPositionedInitialMessages else { return }
                    await Task.yield()
                    guard !Task.isCancelled, !hasPositionedInitialMessages else { return }
                    switch opening.target {
                    case let .search(id):
                        proxy.scrollTo(id, anchor: .center)
                        highlightedMessageID = id
                        highlightClearTask = Task {
                            try? await Task.sleep(for: .seconds(2))
                            guard !Task.isCancelled else { return }
                            highlightedMessageID = nil
                        }
                    case let .unread(id):
                        proxy.scrollTo(id, anchor: .top)
                        // Variable-height lazy rows can change the estimated offset
                        // after the first jump. Correct once unless the user took over.
                        do { try await Task.sleep(for: .milliseconds(150)) }
                        catch { return }
                        guard !Task.isCancelled, !hasPositionedInitialMessages else { return }
                        proxy.scrollTo(id, anchor: .top)
                    case let .latest(id):
                        proxy.scrollTo(id, anchor: .bottom)
                    }
                    hasPositionedInitialMessages = true
                }
                #if os(iOS)
                // Focusing the composer brings the keyboard up over the
                // bottom of this ScrollView. The view itself resizes to
                // stay above the keyboard (standard SwiftUI keyboard
                // avoidance), but nothing told it to scroll further once it
                // shrank, so whatever had been the last few visible bubbles
                // stayed at their old scroll offset — now hidden behind the
                // keyboard instead of sitting above the composer. Confirmed
                // live: opening the keyboard on an already-scrolled-to-
                // bottom conversation covered the newest messages.
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { notification in
                    // NOT gated on isAtScrollBottom: that flag comes from
                    // onScrollGeometryChange, which confirmed live does not
                    // reliably reflect "yes, at the bottom" by the exact
                    // moment this notification fires (logged false here even
                    // when the user was genuinely scrolled to the last
                    // message) — gating on it silently broke this handler
                    // entirely. Always scrolling to the last message when
                    // the keyboard appears is also just the right behavior
                    // here regardless: composing a reply implies you're
                    // about to send into this thread and see your own
                    // message land at the bottom anyway.
                    guard hasPositionedInitialMessages, let last = displayedMessages.last else { return }
                    // Calling scrollTo synchronously here still reported the
                    // bug live ("the chat window doesn't move up with it,"
                    // last message stayed behind the keyboard): at
                    // `willShow` time SwiftUI's own keyboard-avoidance
                    // resize hasn't been applied to this layout pass yet, so
                    // "bottom" was computed against the ScrollView's old,
                    // taller bounds and the scroll landed short. Deferring
                    // one runloop turn (same fix pattern used elsewhere in
                    // this file for analogous layout races — see the
                    // jump-to-latest button and initial-scroll-position
                    // logic above) lets the resize land first. Matching the
                    // keyboard's own animation duration keeps the message
                    // list rising together with the keyboard instead of
                    // visibly catching up a beat after it.
                    let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
                    DispatchQueue.main.async {
                        withAnimation(.easeInOut(duration: duration)) {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
                // Tapping a message to tag/reply to its sender
                // (composerMentionRequest) inserts "@Name " into the
                // composer AND can pop open the mention-suggestions row
                // above it (ChatComposer's `mentionSuggestions`) — both grow
                // the composer taller without the keyboard itself changing
                // size, so the keyboardWillShow handler above never fires
                // again to compensate. Confirmed live: the newest message
                // ended up hidden behind the now-taller composer when
                // replying. Same deferred-scroll treatment as above, just
                // triggered by this action instead of the keyboard's own
                // notification.
                .onChange(of: composerMentionRequest) { _, newValue in
                    guard newValue != nil, hasPositionedInitialMessages, let last = displayedMessages.last else { return }
                    DispatchQueue.main.async {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
                #endif
                }
            }

            if #available(iOS 26, macOS 26, *) {
                // The glass composer needs no rule above it.
                EmptyView()
            } else {
                Divider()
            }
            composeBar
        }
        .navigationTitle(thread.title)
        .keepsNavigationBarVisible()
        // Once a sent message is in the query it no longer needs its
        // optimistic copy; left in place, every later render rebuilt an
        // id set of the whole thread and re-sorted it.
        .onChange(of: messages.count) { _, _ in
            guard !pendingOutgoingMessages.isEmpty else { return }
            let persisted = Set(messages.map(\.id))
            pendingOutgoingMessages.removeAll { persisted.contains($0.id) }
        }
        .task(id: locationTaskKey) {
            guard let selfInfo = connection.selfInfo, selfInfo.latitude != 0 || selfInfo.longitude != 0 else {
                connectedNodeLocationLabel = nil
                return
            }
            connectedNodeLocationLabel = await LocationNaming.cityStateLabel(latitude: selfInfo.latitude, longitude: selfInfo.longitude)
        }
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .principal) {
                chatTitleHeader
            }
            #endif
            if case .room = thread {
                ToolbarItem(placement: .primaryAction) {
                    Button("Room Settings", systemImage: "person.3") {
                        showingRoomAdmin = true
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Search in Conversation", systemImage: "magnifyingglass") {
                    if window.first != nil { updateWindow(.allVisible) }
                    withAnimation { isSearchingInChat.toggle() }
                    if isSearchingInChat {
                        chatSearchFieldFocused = true
                    } else {
                        chatSearchText = ""
                        clearHighlight()
                    }
                }
            }
            #if os(macOS)
            // On the Mac every secondary item sits inline in the window's
            // toolbar, which filled it with icons and pushed the rest into a
            // » overflow. Catch Me Up and Search stay visible; everything
            // else goes in one More menu, as in Mail and Messages.
            ToolbarItem(placement: .primaryAction) { catchMeUpButton }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if case .channel = thread { weatherFilterButton }
                    if !hiddenMessages.isEmpty { keywordFilterButton }
                    if !scheduledMessages.isEmpty { scheduledMessagesButton }
                    if case let .channel(channel) = thread {
                        Divider()
                        notificationLevelPicker(for: channel)
                    }
                    Divider()
                    exportMenu
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .menuIndicator(.hidden)
                .help("More actions for this conversation")
            }
            #else
            if case .channel = thread {
                ToolbarItem(placement: .secondaryAction) { weatherFilterButton }
            }
            if !hiddenMessages.isEmpty {
                ToolbarItem(placement: .secondaryAction) { keywordFilterButton }
            }
            if !scheduledMessages.isEmpty {
                ToolbarItem(placement: .secondaryAction) { scheduledMessagesButton }
            }
            if case let .channel(channel) = thread {
                ToolbarItem(placement: .secondaryAction) { notificationLevelPicker(for: channel) }
            }
            ToolbarItem(placement: .secondaryAction) { catchMeUpButton }
            ToolbarItem(placement: .secondaryAction) { exportMenu }
            #endif
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            StorageVisits.open(storageVisit, profile: connection.profileID, thread: thread.threadID)
        }
        .onDisappear {
            StorageVisits.close(storageVisit)
            readProgress.resetGesture()
            flushVisibleReads()
        }
        // Every link in this conversation — inline text and preview cards —
        // goes through here, so a suspicious one asks first.
        .environment(\.openURL, OpenURLAction { url in
            guard LinkSafety.concerns(for: url).isEmpty else {
                linkPendingConfirmation = url
                return .handled
            }
            return .systemAction
        })
        .confirmationDialog(
            linkConfirmationTitle,
            isPresented: Binding(get: { linkPendingConfirmation != nil }, set: { if !$0 { linkPendingConfirmation = nil } }),
            titleVisibility: .visible
        ) {
            if let url = linkPendingConfirmation, !LinkSafety.concerns(for: url).contains(where: \.isBlock) {
                Button("Open Anyway", role: .destructive) { systemOpenURL(url) }
            }
            Button("Copy Link") {
                if let url = linkPendingConfirmation { copyToClipboard(url.absoluteString) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let url = linkPendingConfirmation {
                Text("\(url.host ?? url.absoluteString)\n\(LinkSafety.concerns(for: url).map(\.explanation).joined(separator: "\n"))")
            }
        }
        .sheet(item: $pathMessage) { message in
            let resolved = resolvedPath(for: message)
            MessagePathView(
                title: "Path", hops: resolved.hops, isReal: resolved.isReal,
                emptyMessage: resolved.isReal
                    ? "No path known yet."
                    : "No path data available for this message — either it uses flood routing (no fixed path exists to decode) or Diagnostics wasn't attached in time to capture it."
            )
        }
        .sheet(isPresented: $showingRoomAdmin) {
            if case let .room(contact, _) = thread {
                RepeaterAdminView(connection: connection, services: services, contact: contact)
            }
        }
        .sheet(item: $detailsMessage) { message in
            MessageDetailsView(message: message, senderDisplayName: detailsSenderName(for: message))
        }
        .sheet(item: $selectingTextMessage) { message in
            SelectMessageTextView(text: message.text)
        }
        .sheet(item: $verifyingMessage) { message in
            // Prefill the signer only where the sender is a known key: a
            // direct chat's peer. Channel posts are anonymous on the wire.
            VerifySignatureView(deviceProfileID: connection.profileID, text: message.text, signerPublicKeyHex: verifySignerKey(for: message))
        }
        .sheet(item: $forwardingMessage) { message in
            ForwardMessageSheet(connection: connection, services: services, initialText: forwardText(for: message))
        }
        .sheet(isPresented: $showingScheduledMessages) {
            ScheduledMessagesListView(scheduledMessages: scheduledMessages)
        }
    }

    /// For an INCOMING message, only the REAL per-message path qualifies —
    /// the contact-stored fallback resolvedPath(for:) also returns doesn't
    /// vary per message and would look identical under every bubble from
    /// the same sender, misleadingly reading as "the path this message
    /// took" when it isn't. For an OUTGOING direct message, that "stored
    /// path" fallback IS the real answer, not a stand-in for one — it's
    /// literally the route the device addressed the packet with, known
    /// deterministically at send time (there's no RX-log correlation for
    /// a packet this device transmitted rather than received). An
    /// outgoing channel message has no path at all to show either way:
    /// channel sends are flood-broadcast, so there's no route to know.
    private func pathSummary(for message: PersistedMessage, index: RepeaterResolver.Index? = nil) -> String? {
        let resolved = resolvedPath(for: message, index: index)
        guard !resolved.hops.isEmpty, resolved.isReal || message.isOutgoing else { return nil }
        let verb = message.isOutgoing ? "sent via " : "via "
        return verb + resolved.hops.joined(separator: " → ")
    }

    /// Prefers the real per-message hops MessagingCenter correlated from
    /// the RX log stream (see its correlatePath doc comment); falls back
    /// to the sending contact's currently-known routing path for direct
    /// messages when no live correlation exists. Each hop hash is
    /// resolved to a contact's name where a known public key matches its
    /// prefix, else shown as raw hex — same convention either way.
    private func resolvedPath(for message: PersistedMessage, index: RepeaterResolver.Index? = nil) -> (hops: [String], isReal: Bool) {
        if let hopsHex = message.pathHopsHex, !hopsHex.isEmpty {
            let hops = resolveHopLabels(hopsHex.split(separator: ",").map(String.init), index: index)
            return (hops, true)
        }
        if case let .direct(contact, peerHex) = thread {
            let resolvedContact = contact ?? findContact(peerHex)
            if let resolvedContact, !resolvedContact.isFloodPath,
               let decoded = decodePathLen(resolvedContact.outPathLength), decoded.hashSize > 0,
               let pathData = Data(hexString: resolvedContact.outPathHex), pathData.count == decoded.byteLength {
                let prefixes = stride(from: 0, to: pathData.count, by: decoded.hashSize).map { start in
                    pathData[pathData.startIndex + start..<pathData.startIndex + start + decoded.hashSize].hexString
                }
                return (resolveHopLabels(prefixes, index: index), false)
            }
        }
        return ([], true)
    }

    /// Names each hop with RepeaterResolver: contacts plus every node heard
    /// advertising, relays only, and — where a prefix matches several —
    /// the one nearest its neighbour in the path, shown as "Name?".
    private func resolveHopLabels(_ prefixes: [String], index: RepeaterResolver.Index? = nil) -> [String] {
        let index = index ?? RepeaterIndexCache.shared.index(for: allContacts)
        let receiver = connection.selfInfo.flatMap { info -> (latitude: Double, longitude: Double)? in
            info.latitude == 0 && info.longitude == 0 ? nil : (info.latitude, info.longitude)
        }
        return RepeaterIndexCache.shared.labels(for: prefixes, in: index, receiver: receiver)
    }

    private var composeBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let roomAccessNotice {
                Text(roomAccessNotice)
                    .font(.caption)
                    .foregroundStyle(roomPostingAllowed ? Color.secondary : Color.orange)
            }
            let address = ChatDraftAddress(profile: connection.profileID, thread: thread.threadID,
                channelIdentity: {
                    guard case let .channel(channel) = thread else { return nil }
                    return channel.secretHex.isEmpty ? "name:" + channel.name : channel.secretHex.lowercased()
                }())
            ChatComposer(
                contacts: allContacts,
                address: address,
                draftRequest: $composerDraftRequest,
                mentionRequest: $composerMentionRequest,
                isSendEnabled: roomPostingAllowed,
                // Only channel broadcasts pay this cost: MeshCore firmware
                // prepends the sending node's own advertised name as a
                // literal "<name>: " text prefix inside the SAME encrypted
                // body before enforcing its length cap — confirmed against
                // MeshCore's own payload-format docs, not something this
                // app adds itself. Direct messages carry real sender
                // identity from their encryption keys, and Room messages
                // carry a structured author prefix from the Room Server,
                // so neither needs to spend text budget identifying the
                // sender the way a channel broadcast does.
                channelSenderName: {
                    if case .channel = thread { return connection.selfInfo?.name ?? connection.displayName }
                    return nil
                }(),
                onSend: send
            ) {
                if case let .channel(channel) = thread {
                    ChannelPhotoButton(channel: channel, connection: connection, messaging: services.messaging)
                        .id(channel.id)
                } else if case let .direct(contact?, peerHex) = thread,
                          contact.typeRawValue == ContactType.chat.rawValue, !contact.isBlocked,
                          contact.publicKeyHex.lowercased() == peerHex.lowercased() {
                    DirectMediaButton(contact: contact, connection: connection, messaging: services.messaging)
                        .id(contact.id)
                    VoiceComposerButton(contact: contact, connection: connection, messaging: services.messaging)
                        .id(contact.id)
                }
            }
            .id(address)
        }
        .padding()
    }

    private var roomPostingAllowed: Bool {
        guard case let .room(contact, _) = thread else { return true }
        return services.repeaterAdmin.canPost(toRoom: contact)
    }

    private var roomAccessNotice: String? {
        guard case let .room(contact, _) = thread,
              let access = services.repeaterAdmin.roomAccessLabel(for: contact) else { return nil }
        return roomPostingAllowed ? "Room access: \(access)." : "Room access: \(access). Posting is not permitted."
    }

    /// Returns whether the message was queued. The composer only clears the
    /// draft on success: it used to clear first, so a send while
    /// disconnected (or to a contact that's gone) silently lost the text.
    private func send(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        guard roomPostingAllowed else { return false }
        let outgoingMessage: PersistedMessage?
        switch thread {
        case let .direct(contact, _):
            outgoingMessage = contact.flatMap { services.messaging.sendDirect(text: text, toContact: $0) }
        case let .room(contact, _):
            outgoingMessage = services.messaging.sendRoom(text: text, toRoom: contact)
        case let .channel(channel):
            outgoingMessage = services.messaging.sendChannel(text: text, channelIndex: channel.index)
        }
        guard let outgoingMessage else {
            ActionToastCenter.shared.show("Not sent: the device isn't connected or this conversation is unavailable. Your text is still in the composer.")
            return false
        }
        pendingOutgoingMessages.append(outgoingMessage)
        return true
    }

    private func flushVisibleReads(atEnd: Bool = false) {
        let notifyEnd = atEnd || endSaveQueued
        endSaveQueued = false
        readPersistenceTask?.cancel()
        readPersistenceTask = nil
        do {
            if try readProgress.markRead(in: modelContext, profile: connection.profileID, threadID: thread.threadID) {
                services.messaging.statusSurfaceDidChange()
                if notifyEnd {
                    NotificationCenter.default.post(name: .swiftMeshReadThroughEnd, object: connection.profileID)
                }
            }
            readSaveFailed = false
        } catch {
            readSaveFailed = true
        }
    }

    // Batch visible rows without postponing persistence on a busy channel.
    private func scheduleVisibleRead(_ message: PersistedMessage, atEnd: Bool) {
        let added = readProgress.capture(message, positioned: hasPositionedInitialMessages, active: scenePhase == .active)
        if atEnd {
            // Promote an existing middle-of-list batch too. Coalesce the visible
            // rows from this layout pass, and flush synchronously on dismissal.
            guard !endSaveQueued else { return }
            endSaveQueued = true
            readPersistenceTask?.cancel()
            readPersistenceTask = Task { @MainActor in
                guard !Task.isCancelled else { return }
                flushVisibleReads()
            }
            return
        }
        guard added, readPersistenceTask == nil else { return }
        readPersistenceTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(500)) }
            catch { return }
            readPersistenceTask = nil
            flushVisibleReads()
        }
    }

    // MARK: - Toolbar items (inline on iPhone and iPad, a More menu on the Mac)

    private var weatherFilterButton: some View {
        Button(showWeatherPostsOnly ? "Show All Messages" : "Weather Posts Only", systemImage: "cloud.sun") {
            if window.first != nil { updateWindow(.allVisible) }
            showWeatherPostsOnly.toggle()
        }
    }

    private var keywordFilterButton: some View {
        Button(showKeywordFilteredMessages ? "Hide Filtered Messages" : "Show Filtered Messages", systemImage: "line.3.horizontal.decrease.circle") {
            updateWindow(.all)
            showKeywordFilteredMessages.toggle()
        }
    }

    private var scheduledMessagesButton: some View {
        Button("\(scheduledMessages.count) Scheduled", systemImage: "clock.badge") {
            showingScheduledMessages = true
        }
    }

    /// All / Mentions Only / Mute for this channel. Mentions Only notifies
    /// only when a message names this node.
    private func notificationLevelPicker(for channel: PersistedChannel) -> some View {
        Picker(selection: Binding(
            get: { channel.notificationLevel },
            set: { level in
                channel.notificationLevel = level
                try? modelContext.save()
                actionToast.show(level.confirmation(for: channel.name))
            }
        )) {
            ForEach(ConversationNotificationLevel.allCases) { level in
                Label(level.title, systemImage: level.systemImage).tag(level)
            }
        } label: {
            Label("Notifications", systemImage: channel.notificationLevel.systemImage)
        }
        .pickerStyle(.menu)
    }

    private var catchMeUpButton: some View {
        Button("Catch Me Up", systemImage: "sparkles") {
            guard MeshLogAnalysisService.isEnabled else {
                actionToast.show("Enable Siri and on-device analysis in Settings → Mesh Analysis.")
                return
            }
            guard let digest = CatchUpDigest(rows: messages, profile: connection.profileID,
                                             thread: thread.threadID, unread: unreadSnapshotIDs,
                                             sender: detailsSenderName(for:)) else {
                actionToast.show("No eligible unread messages.")
                return
            }
            catchMeUpResult = digest
        }
        .disabled(unreadSnapshotIDs.isEmpty || showWeatherPostsOnly)
        .help("Summarize unread messages")
    }

    private var exportMenu: some View {
        Menu {
            Button("Prepare Text Transcript") {
                guard let exportLines else { actionToast.show(String(localized: "Could not load conversation.")); return }
                exportedTextURL = ConversationExporter.writePlainTextFile(title: thread.title, lines: exportLines)
                actionToast.show(exportedTextURL != nil ? "Text ready — tap Share" : "Nothing to export")
            }
            if let exportedTextURL {
                ShareLink("Share Text Transcript", item: exportedTextURL)
            }
            Button("Prepare PDF Transcript") {
                guard let exportLines else { actionToast.show(String(localized: "Could not load conversation.")); return }
                exportedPDFURL = ConversationExporter.writePDFFile(title: thread.title, lines: exportLines)
                actionToast.show(exportedPDFURL != nil ? "PDF ready — tap Share" : "Nothing to export")
            }
            if let exportedPDFURL {
                ShareLink("Share PDF Transcript", item: exportedPDFURL)
            }
        } label: {
            Label("Export Conversation", systemImage: "square.and.arrow.up.on.square")
        }
    }

    #if os(iOS)
    /// The conversation's picture, name and kind in the title bar.
    private var chatTitleHeader: some View {
        HStack(spacing: 8) {
            ConversationAvatar(kind: .init(thread), size: 32, showsKindBadge: false)
            VStack(alignment: .leading, spacing: 0) {
                Text(thread.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(threadKindLabel)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(ConversationAvatar(kind: .init(thread)).tint)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var threadKindLabel: LocalizedStringKey {
        switch thread {
        case .direct: "Direct Message"
        case .room: "Room"
        case .channel: "Channel"
        }
    }
    #endif

    private static let transcriptBottomID = "transcript-bottom"

    /// Jump-to-latest. Deferred a runloop turn so a tap during deceleration
    /// isn't swallowed by the in-flight scroll, then repeated once without
    /// animation: in a long LazyVStack the rows between here and the end
    /// haven't been measured yet, so the first scroll can land short of
    /// the real bottom. The arrow hides when the geometry says it's there.
    private func scrollToLatest(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.3)) {
                proxy.scrollTo(Self.transcriptBottomID, anchor: .bottom)
            }
        }
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            proxy.scrollTo(Self.transcriptBottomID, anchor: .bottom)
        }
    }

    private func senderName(for message: PersistedMessage) -> String? {
        guard case .channel = thread, !message.isOutgoing else { return nil }
        guard let peerHex = message.peerPublicKeyHex else { return nil }
        return findContact(peerHex)?.advertisedName
    }

    /// A mention uses the name alone. Quoting also includes a short
    /// plain-text excerpt. The composer preserves any unsent text.
    private func tagSender(of message: PersistedMessage, quoting: Bool = false) {
        guard !message.isOutgoing else { return }
        let name: String?
        switch thread {
        case .channel:
            // Confirmed live: ChannelMessage carries no sender field at
            // all (MessagingCenter.handleIncomingChannel always persists
            // peerPublicKeyHex as nil for these) — a channel broadcast is
            // anonymous at the protocol level. The "KF4VE: ..." look of
            // real channel traffic is a community convention (people type
            // their own callsign into the message body), not something
            // SwiftMesh parsed out, so senderName(for:) always returns nil
            // here and there's no public key to fall back to either.
            // Best-effort: read that same convention back out of the text.
            name = ChannelTextPrefix.split(message.text)?.sender
                ?? senderName(for: message)
                ?? message.peerPublicKeyHex.map { String($0.prefix(8)) }
                ?? Self.leadingCallsign(in: message.text)
        case let .room(room, _):
            name = message.isRoomAnnouncement
                ? room.advertisedName
                : message.roomAuthorPrefixHex.map { "Author \(String($0.prefix(8)))" }
        case let .direct(contact, peerHex):
            name = contact?.advertisedName ?? findContact(peerHex)?.advertisedName ?? String(peerHex.prefix(8))
        }
        guard let name else {
            actionToast.show("Could not identify the sender.")
            return
        }
        // Matches the real-world mesh convention (confirmed live in the
        // Public channel: "@[KF4VE] yup, hearing you...") rather than a
        // bare "@Name" — square brackets let a multi-word handle like
        // "@[Woody Actual V4]" stay unambiguous about where the tag ends
        // and the reply text begins.
        if quoting {
            let body = message.kind == .channel ? ChannelTextPrefix.body(of: message.text) : message.text
            guard let quote = QuotedReply.prefix(author: name, body: body) else {
                actionToast.show("This message cannot be quoted.")
                return
            }
            composerMentionRequest = quote
        } else {
            composerMentionRequest = "@[\(name)] "
        }
    }

    /// Best-effort read of the "Callsign: message" convention real channel
    /// traffic follows (see tagSender's comment above for why there's
    /// nothing more structured to use for a channel broadcast). Real
    /// callsigns/handles seen live include spaces ("CS GA", "Woody Actual
    /// V4", "N4RET - Pres"), so this only rejects the degenerate cases: no
    /// colon at all, an empty or implausibly long label, or one with no
    /// letters in it at all (a bare "11:30 meet at the ridge" timestamp
    /// isn't a callsign prefix).
    static func leadingCallsign(in text: String) -> String? {
        MessageDisplayUtils.leadingCallsign(in: text)
    }

    private func findContact(_ hex: String) -> PersistedContact? {
        // allContacts is already profile-scoped and resident via @Query —
        // scan it instead of issuing a SwiftData disk fetch (this can run
        // per visible row while the timeline renders).
        allContacts.first { $0.publicKeyHex == hex }
    }

    /// Rounded to ~1km so ordinary GPS jitter doesn't keep re-triggering a
    /// reverse-geocode call — the connected node's location rarely moves
    /// mid-conversation, and when it does, a block-level change is plenty
    /// of precision for a "City, ST" label.
    private var locationTaskKey: String {
        guard let selfInfo = connection.selfInfo else { return "" }
        return String(format: "%.2f,%.2f", selfInfo.latitude, selfInfo.longitude)
    }

    /// Builds a " | "-joined string from `parts` in priority order, adding
    /// each only while the running total still fits `maxBytes` — a
    /// drafted ACK must never exceed what the mesh can actually carry, and
    /// earlier versions of these builders didn't check at all: a sending
    /// node using 3-byte path-hash mode (each hop hex 3x longer than
    /// 1-byte mode) combined with the location label below could push the
    /// total well past the limit. Lower-priority details are silently
    /// dropped rather than truncating one mid-string, since a cut-off
    /// "SNR 12.3 d" reads as corrupted where a missing field reads as
    /// just absent.
    private func assembleWithinBudget(_ parts: [String], maxBytes: Int) -> String {
        ConversationTextBudget.assembleWithinBudget(parts, maxBytes: maxBytes)
    }

    /// Hop count only, never the raw hex path itself — the hex dump is
    /// diagnostic data (already available in the message's own Details
    /// sheet), not something a human reading a chat ACK needs, and its
    /// length scales with the sending node's path-hash mode (1/2/3 bytes
    /// per hop) in a way this draft has no control over.
    private func hopCountDetail(for message: PersistedMessage) -> String? {
        if let hops = message.pathHopsHex, !hops.isEmpty {
            return "\(hops.split(separator: ",").count) hop(s)"
        }
        if let pathLength = message.pathLength, let decoded = decodePathLen(pathLength) {
            return "\(decoded.hopCount) hop(s), path not captured"
        }
        return nil
    }

    /// The details Quick Reply includes, per Settings > Chats > Quick Reply.
    private func quickReplyDetails(for message: PersistedMessage) -> [String] {
        let customLabel = quickReplyLocationLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        return QuickReplyOptions.details(
            locationLabel: customLabel.isEmpty ? connectedNodeLocationLabel : customLabel,
            snr: message.snr,
            rssi: message.rssi,
            hopDetail: hopCountDetail(for: message),
            heardRepeats: message.heardRepeats,
            receivedAt: message.receivedAt,
            includeLocation: quickReplyIncludeLocation,
            includeSignal: quickReplyIncludeSignal,
            includeHops: quickReplyIncludeHops,
            includeTime: quickReplyIncludeTime
        )
    }

    private func receiptText(for message: PersistedMessage) -> String {
        assembleWithinBudget(["ACK received"] + quickReplyDetails(for: message), maxBytes: MeshMessageLimits.maxTextBytes)
    }

    private func resend(_ message: PersistedMessage) {
        guard roomPostingAllowed else {
            actionToast.show("Posting to this room isn’t permitted.")
            return
        }
        Task { @MainActor in
            let result = await services.messaging.retry(message, contactsLookup: findContact)
            actionToast.show(result.notice)
        }
    }

    private func draftAcknowledgement(_ text: String) {
        // A context-menu action runs inside the menu-dismissal transaction.
        // Mutating the composer there forces the full timeline to relayout
        // while UIKit is still animating the menu away, which can stall on a
        // longer conversation. Let that transaction finish first.
        DispatchQueue.main.async {
            composerDraftRequest = text
            actionToast.show("Quick Reply drafted")
        }
    }

    private func channelAcknowledgementTarget(for message: PersistedMessage) -> String {
        if let prefix = message.senderPublicKeyPrefixHex {
            if let contact = allContacts.first(where: { $0.publicKeyHex.lowercased().hasPrefix(prefix.lowercased()) }) {
                return contact.advertisedName
            }
            return prefix.uppercased()
        }
        return Self.leadingCallsign(in: message.text) ?? "sender"
    }

    private func channelAcknowledgementText(for message: PersistedMessage) -> String {
        let target = channelAcknowledgementTarget(for: message)
        let details = ["[ACK] @[\(target)]"] + quickReplyDetails(for: message)
        // Channel broadcasts get the connected node's own name prepended by
        // firmware before this budget applies (see MeshMessageLimits) — use
        // the same reduced ceiling the composer itself enforces, not the
        // flat per-message cap, or this draft could still exceed what the
        // mesh will actually carry once sent.
        let senderName = connection.selfInfo?.name ?? connection.displayName
        return assembleWithinBudget(details, maxBytes: MeshMessageLimits.maxTextBytes(forChannelSenderName: senderName))
    }

    private func watchID(_ sender: (displayName: String, normalizedName: String)) -> String {
        "\(connection.profileID):\(sender.normalizedName)"
    }

    private func isWatching(_ sender: (displayName: String, normalizedName: String)) -> Bool {
        (watchedSenderIDs ?? loadWatchedSenderIDs()).contains(watchID(sender))
    }

    private func loadWatchedSenderIDs() -> Set<String> {
        let profileID = connection.profileID
        let descriptor = FetchDescriptor<ChannelSenderWatch>(predicate: #Predicate { $0.deviceProfileID == profileID })
        let ids = Set(((try? modelContext.fetch(descriptor)) ?? []).map(\.id))
        // Deferred: this can run while SwiftUI is building a row, where
        // writing @State directly isn't allowed.
        Task { @MainActor in watchedSenderIDs = ids }
        return ids
    }

    /// Adds or removes an alert for a claimed channel sender name, on every
    /// channel of this device — fires even on muted or Mentions Only
    /// channels (see ChannelSenderWatch).
    private func setWatching(_ sender: (displayName: String, normalizedName: String), _ watching: Bool) {
        let id = watchID(sender)
        let descriptor = FetchDescriptor<ChannelSenderWatch>(predicate: #Predicate { $0.id == id })
        let existing = (try? modelContext.fetch(descriptor)) ?? []
        if watching {
            if existing.isEmpty {
                modelContext.insert(ChannelSenderWatch(
                    deviceProfileID: connection.profileID,
                    displayName: sender.displayName,
                    normalizedName: sender.normalizedName
                ))
            }
        } else {
            existing.forEach(modelContext.delete)
        }
        try? modelContext.save()
        var ids = watchedSenderIDs ?? []
        if watching { ids.insert(id) } else { ids.remove(id) }
        watchedSenderIDs = ids
        actionToast.show(watching
            ? "You'll be alerted when \(sender.displayName) posts on any channel"
            : "Alerts for \(sender.displayName) turned off")
    }

    @ViewBuilder
    private func messageContextMenu(for message: PersistedMessage) -> some View {
        if !message.isOutgoing {
            Button("Reply", systemImage: "arrowshape.turn.up.left") {
                tagSender(of: message)
            }
            if !message.text.isEmpty && message.kind != .room && message.imageTransferID == nil && ChatCompression.display(message) == nil {
                Button("Quote Reply", systemImage: "text.quote") {
                    tagSender(of: message, quoting: true)
                }
            }
        }
        Button("Details", systemImage: "info.circle") {
            detailsMessage = message
        }
        if !message.text.isEmpty {
            Button("Copy", systemImage: "doc.on.doc") {
                copyToClipboard(message.text)
                actionToast.show("Message copied")
            }
            Button("Translate", systemImage: "character.bubble") {
                MessageTranslationStore.shared.translate(message)
            }
            Button("Select Text", systemImage: "selection.pin.in.out") {
                selectingTextMessage = message
            }
            Button("Forward", systemImage: "arrowshape.turn.up.right") {
                forwardingMessage = message
            }
            Button("Verify Signature…", systemImage: "checkmark.seal") {
                verifyingMessage = message
            }
        }
        Button(message.isBookmarked ? "Remove Bookmark" : "Bookmark", systemImage: message.isBookmarked ? "bookmark.slash" : "bookmark") {
            message.isBookmarked.toggle()
            try? modelContext.save()
            actionToast.show(message.isBookmarked ? "Bookmarked" : "Bookmark removed")
        }
        reactionMenu(for: message)
        if !message.isOutgoing && message.kind == .direct {
            Button("Quick Reply", systemImage: "checkmark.message") {
                draftAcknowledgement(receiptText(for: message))
            }
        }
        if !message.isOutgoing && message.kind == .channel {
            Button("Quick Reply", systemImage: "checkmark.message") {
                draftAcknowledgement(channelAcknowledgementText(for: message))
            }
            // Only meaningful for a channel message that actually claims a
            // `Name: message` label (MeshCore's community convention, not a
            // verified identity — see ChannelSenderFilter's own header
            // note) — a DM/room message already has a real sender, and
            // there's nothing to parse out of an unlabeled channel post.
            if case let .channel(channel) = thread, let sender = ClaimedChannelSender.parse(from: message.text) {
                Button("Ignore \(sender.displayName)", systemImage: "person.fill.xmark") {
                    ignoreSender(sender, in: channel)
                }
            }
            // Same feature as Settings › Channel Sender Rules › Alert on
            // Claimed Sender Post, reachable from the message itself.
            if let sender = ClaimedChannelSender.parse(from: message.text) {
                if isWatching(sender) {
                    Button("Stop Alerts for \(sender.displayName)", systemImage: "bell.slash") {
                        setWatching(sender, false)
                    }
                } else {
                    Button("Alert When \(sender.displayName) Posts", systemImage: "bell.badge") {
                        setWatching(sender, true)
                    }
                }
            }
        }
        if message.isOutgoing && message.deliveryStatus != .sending {
            Button("Resend", systemImage: "arrow.clockwise") {
                resend(message)
            }
        }
        if let url = message.linkPreviewURL.flatMap(URL.init(string:)) {
            ShareLink(item: url)
        }
        // Shown whenever there's something to decode: a real correlated
        // path (any message type — channel included, once MessagingCenter
        // managed to correlate one) or, for direct threads, the sending
        // contact's currently-known path as a fallback. resolvedPath(for:)
        // explains the empty case (flood routing / nothing captured yet)
        // rather than this hiding the button unpredictably.
        let isDirectThread = { if case .direct = thread { true } else { false } }()
        if message.pathHopsHex != nil || isDirectThread {
            Button("View Path", systemImage: "point.3.connected.trianglepath.dotted") {
                pathMessage = message
            }
        }
        Button("Delete", systemImage: "trash", role: .destructive) {
            message.isDeletedLocally = true
            try? modelContext.save()
            services.messaging.statusSurfaceDidChange()
            actionToast.show("Message deleted")
        }
    }

    /// Adds (or no-ops if already present) a `ChannelSenderFilter` for this
    /// claimed name in this channel — the same model the "Channel Sender
    /// Rules" settings screen manages, just reachable directly from the
    /// message that prompted it. Only silences FUTURE messages
    /// (MessagingCenter.handleIncomingChannel checks this before even
    /// persisting one) — this message and anything already received stays.
    private func ignoreSender(_ sender: (displayName: String, normalizedName: String), in channel: PersistedChannel) {
        let id = "\(channel.deviceProfileID):\(channel.index):\(sender.normalizedName)"
        let descriptor = FetchDescriptor<ChannelSenderFilter>(predicate: #Predicate { $0.id == id })
        guard (try? modelContext.fetch(descriptor).first) == nil else {
            actionToast.show("Already ignoring \(sender.displayName)")
            return
        }
        modelContext.insert(ChannelSenderFilter(
            deviceProfileID: channel.deviceProfileID,
            channelIndex: channel.index,
            displayName: sender.displayName,
            normalizedName: sender.normalizedName
        ))
        try? modelContext.save()
        actionToast.show("Ignoring \(sender.displayName) in #\(channel.name)")
    }

    /// Display name for the details sheet header — "You" for outgoing,
    /// otherwise the best sender identity this thread type can offer.
    private var exportLines: [ConversationExporter.Line]? {
        guard let all = try? modelContext.fetch(history.transcript(.all)) else { return nil }
        return mergedMessages(all).map { message in
            ConversationExporter.Line(
                sender: detailsSenderName(for: message),
                timestamp: message.senderTimestamp,
                text: message.imageData != nil ? "📷 Photo" : message.text
            )
        }
    }

    private var linkConfirmationTitle: String {
        guard let url = linkPendingConfirmation else { return "" }
        return LinkSafety.concerns(for: url).contains(where: \.isBlock)
            ? String(localized: "This link is blocked")
            : String(localized: "Open this link?")
    }

    private func verifySignerKey(for message: PersistedMessage) -> String? {
        if message.isOutgoing { return connection.selfInfo?.publicKey.hexString }
        if case let .direct(contact, peerHex) = thread {
            let key = contact?.publicKeyHex ?? peerHex
            return key.count == 64 ? key : nil
        }
        return nil
    }

    /// Prefilled Forward text. A channel post already carries its claimed
    /// sender in the body ("KF4VE: ..."), so it only gets a "Fwd " prefix;
    /// a direct message has its sender added. Your own messages and room
    /// posts (whose author is only a key prefix) forward as-is.
    private func forwardText(for message: PersistedMessage) -> String {
        guard !message.isOutgoing else { return message.text }
        switch thread {
        case .channel:
            return "Fwd \(message.text)"
        case .direct:
            return "Fwd \(detailsSenderName(for: message)): \(message.text)"
        case .room:
            return message.text
        }
    }

    private func detailsSenderName(for message: PersistedMessage) -> String {
        if message.isOutgoing { return "You" }
        switch thread {
        case let .direct(contact, peerHex):
            return contact?.advertisedName ?? findContact(peerHex)?.advertisedName ?? String(peerHex.prefix(8))
        case let .room(room, _):
            if message.isRoomAnnouncement { return room.advertisedName }
            return message.roomAuthorPrefixHex.map { "Author \(String($0.prefix(8)))" } ?? "Room member"
        case .channel:
            return senderName(for: message) ?? Self.leadingCallsign(in: message.text) ?? "Unknown sender"
        }
    }

    private func copyToClipboard(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    @ViewBuilder
    private func reactionMenu(for message: PersistedMessage) -> some View {
        if MeshReaction.outgoing("👍", for: message) != nil {
            Menu("Send Reaction", systemImage: "paperplane") {
                ForEach(["👍", "❤️", "😂", "😮", "😢", "🙏"], id: \.self) { emoji in
                    Button(emoji) {
                        guard let text = MeshReaction.outgoing(emoji, for: message) else { return }
                        _ = send(text)
                    }
                }
            }
        }
        Menu("React Locally", systemImage: "internaldrive") {
            ForEach(["👍", "❤️", "😂", "😮", "😢", "🙏"], id: \.self) { emoji in
                Button(emoji) {
                    message.reactions.append(MessageReaction(emoji: emoji))
                    try? modelContext.save()
                }
            }
        }
    }
}

private struct CatchMeUpView: View {
    let digest: CatchUpDigest
    let showSource: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MeshLogStorage.siriAnalysisEnabledKey) private var enabled = false
    @State private var highlights: [UUID]?
    @State private var loading = true

    var body: some View {
        NavigationStack {
            List {
                if enabled {
                    Section {
                        Text("Showing the latest \(digest.sources.count) of \(digest.eligibleCount) eligible messages unread when you opened this chat.")
                        if loading { ProgressView("Selecting highlights…") }
                    }
                    let selected = highlights ?? digest.fallback
                    Section {
                        ForEach(digest.sources.filter { selected.contains($0.id) }) { source in
                            sourceButton(source)
                        }
                    } header: {
                        Text(highlights == nil ? "Local highlights" : "Apple Intelligence highlights")
                    } footer: {
                        Text("These are excerpts from received messages. Tap one to check the original. Verify requests before acting.")
                    }
                    let attention = digest.sources.filter { $0.attention && !selected.contains($0.id) }
                    if !attention.isEmpty {
                        Section("Other mentions and possible questions") {
                            ForEach(attention) { source in sourceButton(source) }
                        }
                    }
                    let remaining = digest.sources.filter { !$0.attention && !selected.contains($0.id) }
                    if !remaining.isEmpty {
                        DisclosureGroup("Other sampled messages") {
                            ForEach(remaining) { source in sourceButton(source) }
                        }
                    }
                }
            }
            .navigationTitle("Catch Me Up")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #else
            .frame(minWidth: 420, minHeight: 450)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task(id: digest.id) {
            let result = await digest.highlights()
            guard !Task.isCancelled, enabled else { return }
            highlights = result
            loading = false
        }
        .onChange(of: enabled, initial: true) { if !enabled { dismiss() } }
    }

    private func sourceButton(_ source: CatchUpDigest.Source) -> some View {
        Button {
            showSource(source.id)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(verbatim: source.sender).font(.subheadline.bold()).lineLimit(1)
                    Spacer()
                    Text(source.receivedAt, format: .dateTime.month().day().hour().minute())
                        .font(.caption).foregroundStyle(.secondary)
                    Image(systemName: "arrow.up.forward").accessibilityHidden(true)
                }
                Text(verbatim: source.body).lineLimit(4)
                if source.mention { Label("Mention", systemImage: "at").font(.caption) }
                if source.question { Label("Possible question", systemImage: "questionmark.bubble").font(.caption) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Show original message")
    }
}

/// "New Messages" separator shown above the first message that was unread
/// when the conversation opened. The anchor id is snapshotted (see
/// `TranscriptOpening.dividerID`), so it stays put for the whole visit even after
/// the deferred mark-as-read pass flips the underlying isRead flags.
private struct NewMessagesDivider: View {
    var body: some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(Color.accentColor.opacity(0.4))
                .frame(height: 1)
            Text("New Messages")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.accentColor, in: Capsule())
                .fixedSize()
            Rectangle()
                .fill(Color.accentColor.opacity(0.4))
                .frame(height: 1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("New messages below")
    }
}

/// Owns all typing and focus state so keyboard activity does not invalidate
/// ChatDetailView's transcript, message queries, or context-menu actions.
private struct ChatComposer<Attachments: View>: View {
    let contacts: [PersistedContact]
    let address: ChatDraftAddress
    private var deviceProfileID: String { address.profile }
    private var threadID: String { address.thread }
    @Binding var draftRequest: String?
    @Binding var mentionRequest: String?
    let isSendEnabled: Bool
    /// Non-nil only for channel threads — see the call site's comment for
    /// why channel messages (and only channel messages) need less room for
    /// the user's own typed text than MeshMessageLimits.maxTextBytes alone
    /// would suggest.
    let channelSenderName: String?
    /// Returns whether the text was actually queued; the draft is only
    /// cleared then.
    let onSend: (String) -> Bool
    @ViewBuilder let attachments: () -> Attachments

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    // Swift String equality treats canonically equivalent spellings as
    // equal, even when one costs more radio bytes. Keep that distinction
    // through SwiftUI state updates, autosave and conflict resolution.
    private struct DraftText: Equatable {
        var text: String
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.text.utf8.elementsEqual(rhs.text.utf8)
        }
    }

    @State private var currentText = DraftText(text: "")
    private var draft: String {
        get { currentText.text }
        nonmutating set { currentText = DraftText(text: newValue) }
    }
    @State private var savedText: DraftText?
    private var savedDraft: String? {
        get { savedText?.text }
        nonmutating set { savedText = newValue.map(DraftText.init) }
    }
    @State private var draftStorageFailed = false
    @State private var conflict: DraftText?
    @State private var confirmingCompression = false
    @State private var shortening: DraftShortener?
    @AppStorage(MeshLogStorage.siriAnalysisEnabledKey) private var analysisEnabled = false

    private var compressedDraft: String? {
        guard !threadID.hasPrefix("room:"), isSendEnabled else { return nil }
        let source = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let wire = ChatCompression.smallerWireText(source),
              wire.utf8.count <= effectiveMaxTextBytes else { return nil }
        return wire
    }
    /// Bumped on each successful send so the send button bounces.
    @State private var sentCount = 0
    @State private var requestedFocus = false
    @State private var showingCannedMessagesManager = false
    @State private var showingScheduleSheet = false
    @State private var showingMECPReportSheet = false
    @AppStorage("showMECPButtonInChat") private var showMECPButtonInChat = false
    private var cannedMessages: [String] { CannedMessageStore.shared.messages }
    #if os(macOS)
    /// A plain fixed 34pt never grows for users on a larger accessibility
    /// text size, clipping the composer's own text at larger settings.
    @ScaledMetric(relativeTo: .body) private var macComposerHeight: CGFloat = 34
    #endif

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var comparingDrafts = false
    @State private var changedAgain = false

    private func resolveDraft(useSaved: Bool, expected: String) {
        do {
            if useSaved {
                let latest = try address.load(in: modelContext.container)
                savedDraft = latest
                draft = latest
                conflict = nil
                draftStorageFailed = false
            } else if try !saveDraft(draft, replacing: expected) {
                changedAgain = true
                return
            }
            comparingDrafts = false
            changedAgain = false
        } catch {
            draftStorageFailed = true
        }
    }

    @ViewBuilder private func draftChoices(_ saved: String) -> some View {
        Button("Use Saved") { resolveDraft(useSaved: true, expected: saved) }
            .accessibilityHint("Discards your edits and loads the latest saved draft.")
        Button(draft.isEmpty ? "Clear Saved" : "Keep Mine") {
            resolveDraft(useSaved: false, expected: saved)
        }
        .accessibilityHint(draft.isEmpty
            ? Text("Deletes the saved draft.")
            : Text("Replaces the saved draft with your edits."))
    }

    @ViewBuilder private func conflictStatus() -> some View {
        if draftStorageFailed {
            Text("Couldn’t access the saved draft. Try again.")
        } else if changedAgain {
            Text("The saved draft changed again. Review the new version.")
                .foregroundStyle(Color.accessibleError)
        }
    }

    private func conflictNotice(_ saved: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Draft conflict").bold().accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            Button("Compare Drafts…") { comparingDrafts = true }
                .fixedSize(horizontal: false, vertical: true)
                .keyboardShortcut("j", modifiers: [.command, .shift])
                .accessibilityHint("The saved draft changed. Review both versions before choosing.")
            if !typeSize.isAccessibilitySize {
                Text(verbatim: saved.isEmpty ? String(localized: "Saved draft was cleared.") : saved)
                    .lineLimit(3)
                    .accessibilityLabel(Text("Saved draft"))
                    .accessibilityValue(Text(verbatim: saved.isEmpty ? String(localized: "Empty") : saved))
                ViewThatFits(in: .horizontal) {
                    HStack { draftChoices(saved) }
                    VStack(alignment: .leading) { draftChoices(saved) }
                }
            }
            conflictStatus()
        }
        .font(.caption)
    }

    @ViewBuilder private var messageField: some View {
        #if os(macOS)
        // Fills the row, like the field in Messages; it was a small
        // bordered box squeezed between the buttons.
        MacChatComposer(text: $currentText.text, onSend: submit)
            .frame(maxWidth: .infinity)
            .frame(height: macComposerHeight)
            .overlay(alignment: .leading) {
                if draft.isEmpty {
                    Text("Message")
                        .foregroundStyle(.tertiary)
                        // textContainerInset (7) + line fragment padding (5).
                        .padding(.leading, 12)
                        .allowsHitTesting(false)
                }
            }
        #else
        ChatMessageTextField(text: $currentText.text, requestFocus: $requestedFocus, onSend: submit)
        #endif
    }

    private var byteCounter: some View {
        Text("\(MeshMessageLimits.byteCount(for: draft))/\(effectiveMaxTextBytes)")
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(isOverLimit ? Color.accessibleError : Color.secondary)
            .accessibilityLabel(
                "\(MeshMessageLimits.byteCount(for: draft)) of \(effectiveMaxTextBytes) bytes used"
            )
    }

    var body: some View {
        HStack {
            if !typeSize.isAccessibilitySize { attachments() }
            composer
        }
        .accessibilityElement(children: .contain)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let saved = conflict?.text {
                conflictNotice(saved)
            } else if draftStorageFailed {
                HStack {
                    Label("Couldn’t access the saved draft.", systemImage: "exclamationmark.triangle")
                    Spacer()
                    Button("Retry") { persistDraft() }
                        .accessibilityHint("Tries to save the current draft again.")
                }
                .font(.caption)
            }
            if !mentionSuggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(mentionSuggestions) { contact in
                            Button(contact.advertisedName) { insertMention(contact) }
                                .buttonStyle(.bordered)
                                .font(.caption)
                        }
                    }
                    .padding(.top, 6)
                }
            }
            if typeSize.isAccessibilitySize {
                HStack {
                    attachments().dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    Spacer(minLength: 0)
                    byteCounter
                }
                messageField.modifier(ComposerFieldBackground())
            }
            HStack {
                Menu {
                    if cannedMessages.isEmpty {
                        Text("No canned messages yet")
                    } else {
                        ForEach(cannedMessages, id: \.self) { message in
                            Button(message) { draft = message; requestedFocus = true }
                        }
                    }
                    Divider()
                    Button("Manage Canned Messages…") { showingCannedMessagesManager = true }
                } label: {
                    Image(systemName: "quote.bubble")
                }
                .accessibilityLabel("Canned messages")
                if showMECPButtonInChat {
                    Button {
                        showingMECPReportSheet = true
                    } label: {
                        Image(systemName: "light.beacon.max.fill")
                    }
                    .foregroundStyle(.red)
                    .accessibilityLabel("Send MECP emergency report")
                }
                if !typeSize.isAccessibilitySize { messageField }
                if typeSize.isAccessibilitySize { Spacer(minLength: 0) } else { byteCounter }
                Button { _ = submit() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                        .symbolEffect(.bounce, value: sentCount)
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !isSendEnabled || isOverLimit)
                .accessibilityLabel("Send message")
                .contextMenu {
                    Button("Schedule Send…", systemImage: "clock") {
                        showingScheduleSheet = true
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isOverLimit)
                }
            }
            .modifier(ComposerFieldBackground())
            if analysisEnabled && !draft.isEmpty {
                Button {
                    guard let request = DraftShortener(draft: draft, address: address, limit: effectiveMaxTextBytes) else {
                        ActionToastCenter.shared.show("Use a plain text draft of up to 1,024 bytes.")
                        return
                    }
                    shortening = request
                } label: {
                    Label {
                        Text("Shorten Draft…")
                    } icon: {
                        if !typeSize.isAccessibilitySize { Image(systemName: "wand.and.stars") }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .font(.caption)
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .accessibilityHint("Reviews a shorter version without sending.")
            }
            if let compressedDraft {
                let originalSize = draft.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count
                Button("Send compressed (\(originalSize) → \(compressedDraft.utf8.count) bytes)…") {
                    confirmingCompression = true
                }
                .font(.caption)
                .confirmationDialog("Send compressed text?", isPresented: $confirmingCompression, titleVisibility: .visible) {
                    Button("Send Compressed") {
                        guard self.compressedDraft == compressedDraft, onSend(compressedDraft) else { return }
                        draft = ""
                        persistDraft()
                        sentCount += 1
                    }
                } message: {
                    Text("Use only with compatible peers. Other apps, notifications and automations may see encoded text. Compression does not provide privacy.")
                }
            }
            if isOverLimit && compressedDraft == nil {
                Text("Message is too long to send over the mesh — trim it by \(MeshMessageLimits.byteCount(for: draft) - effectiveMaxTextBytes) bytes.")
                    .font(.caption2)
                    .foregroundStyle(Color.accessibleError)
            }
        }
        .sheet(isPresented: $comparingDrafts) {
            if let saved = conflict?.text {
                DraftComparisonView(local: draft, saved: saved) {
                    conflictStatus()
                    draftChoices(saved)
                }
                .dynamicTypeSize(typeSize)
            }
        }
        .sheet(item: $shortening) { request in
            ShortenDraftView(request: request) { proposal in
                guard let replacement = request.accepted(proposal, draft: draft, address: address,
                    limit: effectiveMaxTextBytes, enabled: MeshLogAnalysisService.isEnabled) else { return false }
                guard let savedDraft, conflict == nil else { return false }
                guard try saveDraft(replacement, replacing: savedDraft) else { return false }
                draft = replacement
                return true
            }
            .dynamicTypeSize(typeSize)
        }
        .onAppear { restoreDraft() }
        .task(id: currentText) {
            if let savedDraft, draft.utf8.elementsEqual(savedDraft.utf8) { return }
            if !draft.isEmpty {
                do { try await Task.sleep(for: .milliseconds(350)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            persistDraft()
        }
        .onDisappear { persistDraft() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { persistDraft() }
        }
        .sheet(isPresented: $showingCannedMessagesManager) {
            CannedMessagesManageView()
        }
        .sheet(isPresented: $showingMECPReportSheet) {
            SendMECPReportView(maxBytes: effectiveMaxTextBytes) { report in
                // A report must never replace or clear an unrelated saved draft.
                queueText(report.encoded)
            }
        }
        .sheet(isPresented: $showingScheduleSheet) {
            ScheduleMessageSheet(text: draft) { scheduledAt in
                try ScheduledMessageQueue(container: modelContext.container).enqueue(
                    draft: &draft, profile: deviceProfileID, threadID: threadID, at: scheduledAt
                )
                persistDraft()
                ActionToastCenter.shared.show("Message scheduled")
            }
        }
        .onChange(of: draftRequest) { _, request in
            guard let request else { return }
            draft = request
            draftRequest = nil
            requestedFocus = true
        }
        .onChange(of: mentionRequest) { _, name in
            guard let prefix = name else { return }
            mentionRequest = nil
            guard let updated = QuotedReply.inserting(prefix, into: draft, limit: effectiveMaxTextBytes) else {
                ActionToastCenter.shared.show("Reply exceeds the radio limit. Your draft is unchanged.")
                return
            }
            draft = updated
            requestedFocus = true
        }
    }

    private var effectiveMaxTextBytes: Int {
        if let channelSenderName {
            return MeshMessageLimits.maxTextBytes(forChannelSenderName: channelSenderName)
        }
        return MeshMessageLimits.maxTextBytes
    }

    private var isOverLimit: Bool {
        MeshMessageLimits.byteCount(for: draft) > effectiveMaxTextBytes
    }

    private var mentionQuery: String? {
        guard let lastAt = draft.range(of: "@", options: .backwards) else { return nil }
        let afterAt = draft[lastAt.upperBound...]
        guard !afterAt.contains(where: { $0.isWhitespace }) else { return nil }
        return String(afterAt)
    }

    private var mentionSuggestions: [PersistedContact] {
        guard let mentionQuery else { return [] }
        let matches = mentionQuery.isEmpty
            ? contacts
            : contacts.filter { $0.advertisedName.localizedCaseInsensitiveContains(mentionQuery) }
        return Array(matches.sorted { $0.advertisedName < $1.advertisedName }.prefix(5))
    }

    private func insertMention(_ contact: PersistedContact) {
        guard let lastAt = draft.range(of: "@", options: .backwards) else { return }
        draft.replaceSubrange(lastAt.lowerBound..<draft.endIndex, with: "@[\(contact.advertisedName)] ")
        requestedFocus = true
    }

    @discardableResult
    private func submit() -> Bool {
        guard queueText(draft) else { return false }
        draft = ""
        persistDraft()
        return true
    }

    private func queueText(_ input: String) -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, isSendEnabled, MeshMessageLimits.byteCount(for: text) <= effectiveMaxTextBytes,
              onSend(text) else { return false }
        sentCount += 1
        return true
    }

    private func restoreDraft() {
        guard savedDraft == nil else { return }
        do {
            let restored = try address.load(in: modelContext.container)
            savedDraft = restored
            if draft.isEmpty { draft = restored }
            draftStorageFailed = false
        } catch {
            draftStorageFailed = true
        }
    }

    private func persistDraft() {
        if savedDraft == nil { restoreDraft() }
        guard let savedDraft, conflict == nil else { return }
        guard !draft.utf8.elementsEqual(savedDraft.utf8) else {
            if draftStorageFailed { draftStorageFailed = false }
            return
        }
        do {
            try saveDraft(draft, replacing: savedDraft)
        } catch {
            draftStorageFailed = true
        }
    }

    @discardableResult
    private func saveDraft(_ text: String, replacing expected: String) throws -> Bool {
        do {
            try address.save(text, in: modelContext.container, replacing: expected)
            savedDraft = text
            conflict = nil
            draftStorageFailed = false
            return true
        } catch ChatDraftAddress.DraftError.changed(let current) {
            conflict = DraftText(text: current)
            draftStorageFailed = false
            return false
        }
    }
}

#if os(iOS)
/// Keeps keyboard focus local to the input control. When focus was owned by
/// ChatDetailView, tapping the composer invalidated the entire message
/// timeline before UIKit could present the keyboard.
private struct ChatMessageTextField: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var text: String
    @Binding var requestFocus: Bool
    let onSend: () -> Bool
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("Message", text: $text, axis: .vertical)
            .modifier(ComposerTextFieldStyle())
            .lineLimit(typeSize.isAccessibilitySize ? 1...2 : 1...5)
            .focused($isFocused)
            .accessibilityLabel("Message")
            .onChange(of: requestFocus) { _, shouldFocus in
                guard shouldFocus else { return }
                isFocused = true
                requestFocus = false
            }
            .onKeyPress(keys: [.return]) { press in
                guard !press.modifiers.contains(.shift) else { return .ignored }
                _ = onSend()
                return .handled
            }
    }
}
#endif

#if os(macOS)
private struct MacChatComposer: NSViewRepresentable {
    @Binding var text: String
    let onSend: () -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ReturnSendingTextView()
        textView.setAccessibilityLabel(String(localized: "Message"))
        textView.delegate = context.coordinator
        textView.onSend = onSend
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = .systemFont(ofSize: NSFont.systemFontSize)
        textView.textContainerInset = NSSize(width: 7, height: 5)
        textView.backgroundColor = .clear
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true

        let scrollView = NSScrollView()
        // On macOS 26 it sits inside the composer's rounded glass field,
        // so it draws no box of its own; earlier systems have no such field
        // and keep the bezel.
        if #available(macOS 26, *) {
            scrollView.borderType = .noBorder
            scrollView.drawsBackground = false
        } else {
            scrollView.borderType = .bezelBorder
        }
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? ReturnSendingTextView else { return }
        // Refreshed on every update, not just in makeNSView: SwiftUI can
        // reuse this NSView for a different conversation, and a send
        // closure captured once kept posting into the first chat opened.
        textView.onSend = onSend
        if !textView.string.utf8.elementsEqual(text.utf8) {
            textView.string = text
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding private var text: String

        init(text: Binding<String>) {
            _text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text = textView.string
        }
    }
}

final class ReturnSendingTextView: NSTextView {
    var onSend: (() -> Bool)?

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        let hasModifier = event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty == false
        if isReturn && !hasModifier {
            // Let the input method handle candidate confirmation. The same
            // physical press may keep repeating after marked text clears.
            if hasMarkedText() {
                super.keyDown(with: event)
                return
            }
            guard !event.isARepeat else { return }
            // Clear immediately on success so rapid typing after send doesn't
            // race SwiftUI's deferred updateNSView. On a rejected send (over
            // the limit, posting not allowed, not connected) the text stays,
            // matching the draft binding instead of silently diverging.
            if onSend?() == true {
                string = ""
            }
            return
        }
        super.keyDown(with: event)
    }
}
#endif

/// On iOS and macOS 26 and later the composer row (canned messages, text,
/// byte count, send) sits in one glass field, like Messages; earlier
/// systems keep the bordered text field on its own.
private struct ComposerFieldBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *) {
            content
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassBackground(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        } else {
            content
        }
    }
}

#if os(iOS)
/// Plain inside the composer's glass field where available; the rounded
/// border it had before otherwise.
private struct ComposerTextFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.textFieldStyle(.plain)
        } else {
            content.textFieldStyle(.roundedBorder)
        }
    }
}
#endif

/// Keep picker state scoped to a single channel and prepare the bytes once.
private struct ChannelPhotoButton: View {
    let channel: PersistedChannel
    let connection: DeviceConnection
    let messaging: MessagingCenter
    @Environment(\.modelContext) private var context
    @State private var item: PhotosPickerItem?
    @State private var draft: Draft?

    private struct Draft: Identifiable {
        let id = UUID()
        let channelIndex: UInt8
        let fingerprint: Data
        let session: MeshCoreSession
        let jpeg: Data
        let summary: String
    }

    var body: some View {
        let loading = item != nil
        PhotosPicker(selection: $item, matching: .images) {
            if loading { ProgressView() } else { Image(systemName: "photo") }
        }
        .accessibilityLabel("Attach photo")
        .disabled(connection.state != .connected || item != nil)
        .task(id: item) {
            guard let item else { return }
            defer { if !Task.isCancelled { self.item = nil } }
            let index = channel.index
            let profile = connection.profileID
            guard let session = connection.currentSession,
                  let fingerprint = ChannelDestination.current(in: context, profile: profile, index: index) else {
                ActionToastCenter.shared.show("Reconnect and refresh the channel before attaching a photo.")
                return
            }
            let input = try? await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled else { return }
            let jpeg = await Task.detached(priority: .userInitiated) {
                input.flatMap { ImageTransferService.prepareJPEG(from: $0) }
            }.value
            guard !Task.isCancelled, connection.currentSession === session else { return }
            guard let jpeg, let plan = MediaAirtime.photo(bytes: jpeg.count) else {
                ActionToastCenter.shared.show("Could not prepare this photo. Try another image.")
                return
            }
            var summary = "\(jpeg.count.formatted()) bytes · \(plan.packets) packets"
            if let radio = connection.selfInfo,
               let seconds = plan.seconds(bandwidthKHz: radio.radioBandwidth, sf: Int(radio.radioSpreadingFactor),
                                          codingRate: Int(radio.radioCodingRate)) {
                summary += " · at least \(seconds.formatted(.number.precision(.fractionLength(1)))) s of airtime"
            }
            draft = Draft(channelIndex: index, fingerprint: fingerprint, session: session, jpeg: jpeg, summary: summary)
        }
        .alert("Send photo to \(channel.name)?", isPresented: Binding(
            get: { draft != nil }, set: { if !$0 { draft = nil } }
        ), presenting: draft) { photo in
            Button("Send Photo") {
                guard connection.state == .connected, connection.currentSession === photo.session,
                      channel.index == photo.channelIndex,
                      messaging.sendImage(photo.jpeg, toChannel: photo.channelIndex, expected: photo.fingerprint) != nil else {
                    ActionToastCenter.shared.show("Photo not queued. Check the radio and channel, then try again.")
                    return
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { photo in
            Text("\(photo.summary)\n\nSwiftMesh only. Everyone on this channel receives the transfer. Missing packets prevent display. Mesh overhead and relays add airtime.")
        }
    }
}
