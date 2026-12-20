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

struct ChatDetailView: View {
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

    @State private var photoPickerItem: PhotosPickerItem?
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
    /// Snapshot of the first unread message when the conversation opened.
    /// Captured once because scheduleMarkThreadAsRead() flips isRead ~500ms
    /// later — a live-computed divider would vanish almost immediately.
    @State private var newMessagesDividerID: UUID?
    /// Snapshot of which messages were unread when the conversation
    /// opened, captured alongside newMessagesDividerID for the same
    /// reason: scheduleMarkThreadAsRead() flips isRead ~500ms after
    /// appear, long before a person could plausibly notice "Catch Me Up"
    /// and tap it — a live isRead check would already be empty by then.
    @State private var unreadSnapshotIDs: Set<UUID> = []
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
    @State private var isCatchingUp = false
    @State private var catchMeUpResult: CatchMeUpResult?
    @Environment(\.dismiss) private var dismiss
    @State private var composerDraftRequest: String?
    @State private var composerMentionRequest: String?
    @State private var readPersistenceTask: Task<Void, Never>?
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

    init(connection: DeviceConnection, services: DeviceServices, thread: ChatThread, scrollToMessageID: UUID? = nil) {
        self.connection = connection
        self.services = services
        self.thread = thread
        self.scrollToMessageID = scrollToMessageID
        let profileID = connection.profileID
        _allContacts = Query(filter: #Predicate<PersistedContact> { $0.deviceProfileID == profileID })
        let threadID = thread.threadID
        _scheduledMessages = Query(
            filter: #Predicate<ScheduledMessage> { $0.deviceProfileID == profileID && $0.threadID == threadID },
            sort: \ScheduledMessage.scheduledAt
        )
        switch thread {
        case let .direct(_, peerHex):
            _messages = Query(
                filter: #Predicate<PersistedMessage> {
                    $0.deviceProfileID == profileID && $0.isDeletedLocally == false && $0.peerPublicKeyHex == peerHex
                },
                // receivedAt, not senderTimestamp: MeshCore is a
                // store-and-forward mesh, so a message's claimed send time
                // (set by the ORIGIN node, whose clock this phone can't
                // vouch for, and which can sit in a relay queue for an
                // unpredictable stretch before reaching this device) is
                // not a reliable ordering key. Sorting by it let a
                // message that took a slow path arrive and insert itself
                // back into the MIDDLE of history this device had already
                // displayed and marked read — confirmed live: "it puts
                // the 'New Messages' tag way above even my last post,"
                // because the unread divider (which anchors on the first
                // unread message in display order) landed on exactly that
                // late arrival. receivedAt is this device's own clock,
                // stamped the moment the row was actually persisted here
                // — always monotonically increasing, so new content can
                // only ever appear at the bottom, where "new" belongs.
                sort: \.receivedAt
            )
        case let .room(_, roomHex):
            let roomKindRawValue = MessageKind.room.rawValue
            _messages = Query(
                filter: #Predicate<PersistedMessage> {
                    $0.deviceProfileID == profileID && $0.isDeletedLocally == false && $0.kindRawValue == roomKindRawValue && $0.peerPublicKeyHex == roomHex
                },
                sort: \.receivedAt
            )
        case let .channel(channel):
            let index = channel.index
            _messages = Query(
                filter: #Predicate<PersistedMessage> {
                    $0.deviceProfileID == profileID && $0.isDeletedLocally == false && $0.channelIndex == index
                },
                sort: \.receivedAt
            )
        }
    }

    private var threadMessages: [PersistedMessage] {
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
        VStack(alignment: .leading, spacing: 8) {
            if message.id == newMessagesDividerID {
                NewMessagesDivider()
            }
            MessageBubbleView(
                message: message,
                senderName: senderName(for: message),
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
        senderKey(for: earlier) == senderKey(for: later)
            && later.receivedAt.timeIntervalSince(earlier.receivedAt) <= 300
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

    private func firstUnreadMessageID(in messages: [PersistedMessage]) -> UUID? {
        messages.first(where: { !$0.isOutgoing && !$0.isRead })?.id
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
                    if isSearchingInChat {
                        chatSearchBar(displayedMessages: displayedMessages, proxy: proxy)
                        Divider()
                    }
                ZStack(alignment: .bottomTrailing) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            // Identity must be the message id, not the index:
                            // index identity makes an insert look like "every
                            // row after N changed", which defeats lazy reuse,
                            // resets per-bubble @State (translation, highlight
                            // cache), and breaks append animations.
                            ForEach(Array(displayedMessages.enumerated()), id: \.element.id) { index, message in
                                transcriptRow(index: index, message: message, in: displayedMessages, hopIndex: hopIndex, contactsByName: contactsByName)
                            }
                            // The very end of the transcript, past the last
                            // bubble's footer and padding, for jump-to-latest.
                            Color.clear
                                .frame(height: 1)
                                .id(Self.transcriptBottomID)
                        }
                        .padding()
                    }
                    #if os(iOS)
                    .scrollDismissesKeyboard(.interactively)
                    #endif
                    // Drives the jump-to-latest button from real scroll
                    // geometry. A lazy-stack sentinel with onAppear/onDisappear
                    // did this before, but toggling the button changed the
                    // hosting view's minimum size, which re-ran the macOS
                    // split view's constraint pass, which re-windowed the lazy
                    // stack and re-fired the sentinel — an Update Constraints
                    // storm AppKit terminates with NSGenericException. This
                    // action only fires when the computed value changes, so it
                    // cannot oscillate within a layout pass.
                    .onScrollGeometryChange(for: Int.self) { geometry in
                        // Distance between current scroll position and the
                        // true maximum offset. Uses containerSize/contentSize
                        // directly to avoid ambiguity with contentInsets
                        // (which vary unpredictably with keyboard safe-area
                        // adjustments across iOS versions). CGFloat fires on
                        // every geometry change rather than only on Bool
                        // transitions, so the threshold crossing can't be
                        // missed.
                        //
                        // Deliberately NOT clamped to 0 here. contentOffset.y
                        // can never legitimately exceed maxOffset from real
                        // user scrolling — UIScrollView itself prevents
                        // that — so a negative result only happens when
                        // contentSize hasn't caught up yet with a
                        // just-inserted row: a transient SwiftUI layout race
                        // seen specifically during a burst of rapid inserts
                        // (confirmed live — reported while "synchronizing
                        // messages from the node," which drains queued
                        // messages one every ~100ms on reconnect). Clamping
                        // this to 0 collapsed that race into the same value
                        // as "genuinely at the bottom," which is exactly
                        // what forced a scroll-to-bottom mid-sync even while
                        // scrolled away reading history. The action below
                        // treats a negative value as "don't trust this
                        // tick" instead.
                        let maxOffset = max(0, geometry.contentSize.height - geometry.containerSize.height)
                        let distanceFromBottom = maxOffset - geometry.contentOffset.y
                        // Reduced to a tri-state here, in the transform, so
                        // the action only runs when it changes rather than
                        // on every momentum-scroll frame: -1 = untrusted
                        // tick, 0 = scrolled into history, 1 = at bottom.
                        if distanceFromBottom < 0 { return -1 }
                        return distanceFromBottom <= 150 ? 1 : 0
                    } action: { _, state in
                        // 44pt was too tight — a message bubble is taller
                        // than that, so scrolling up by even a sliver (one
                        // partial row) immediately crossed it and popped the
                        // arrow back in. Confirmed live: "if you scroll
                        // slightly below the last message, the arrow
                        // reappears." 150pt tolerates that slop while still
                        // catching a genuine scroll into history.
                        guard state >= 0 else { return }
                        let isAtBottom = state == 1
                        // Confirmed live: "[Invalid Configuration]
                        // <OnScrollGeometryChange Modifier> tried to update
                        // multiple times per frame" + visible scroll
                        // stutter. This fires on essentially every frame
                        // during momentum scrolling; writing isAtScrollBottom
                        // synchronously here toggles the jump-arrow button's
                        // existence in the same transaction SwiftUI is still
                        // computing THIS geometry change in, which is
                        // exactly the "updated twice in one frame" case the
                        // diagnostic is warning about. Deferring one runloop
                        // turn — the same technique already used elsewhere
                        // in this file for analogous same-transaction races
                        // — moves the write out of that transaction instead.
                        DispatchQueue.main.async {
                            if isAtScrollBottom != isAtBottom { isAtScrollBottom = isAtBottom }
                        }
                    }
                    // Pull to refresh fetches anything still queued on the node.
                    .refreshable {
                        await connection.currentSession?.requestMessageDrain()
                    }
                    .onChange(of: displayedMessages.count) { oldCount, newCount in
                        // Only pull the view to the bottom when the user is
                        // already there — OR the user has explicitly opted
                        // into always following the live conversation
                        // (Settings > Chats), overriding the "don't yank
                        // someone away from history" courtesy entirely.
                        //
                        // Used to also override on isKeyboardVisible (any
                        // time the keyboard was up at all), to cover a reply
                        // landing just short of the old, tight 44pt "at
                        // bottom" threshold while composing. That threshold
                        // is now 150pt (see onScrollGeometryChange above),
                        // which already covers that gap on its own — and the
                        // keyboard override had a real cost: the keyboard
                        // can stay up while the user scrolls away to read
                        // history (it doesn't dismiss just because they
                        // scrolled), so it kept yanking them back to the
                        // bottom on every new arrival regardless of how far
                        // they'd deliberately scrolled. Confirmed live: "I
                        // had scrolled up... a new message came in and it
                        // scrolled all the way down." isAtScrollBottom alone
                        // (plus the one-time jump in keyboardWillShow below)
                        // is the correct signal here.
                        guard hasPositionedInitialMessages, isAtScrollBottom || alwaysAutoScrollToLatest else { return }
                        if newCount > oldCount, let last = displayedMessages.last {
                            // Deferred one runloop turn: a brand-new row
                            // added to the LazyVStack this same update cycle
                            // isn't necessarily laid out yet when scrollTo
                            // runs synchronously, so the scroll can land
                            // short of the real bottom — same class of race
                            // as the keyboard-show handler above, just
                            // triggered by new content instead of a keyboard
                            // resize. Confirmed live: messages still landed
                            // behind the keyboard with Always Auto-Scroll on.
                            DispatchQueue.main.async {
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    proxy.scrollTo(last.id, anchor: .bottom)
                                }
                            }
                        }
                    }

                    if hasPositionedInitialMessages && !isAtScrollBottom {
                        Button {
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
                .task(id: displayedMessages.count) {
                    guard !hasPositionedInitialMessages else { return }

                    unreadSnapshotIDs = Set(displayedMessages.filter { !$0.isOutgoing && !$0.isRead }.map(\.id))

                    if let targetID = scrollToMessageID, displayedMessages.contains(where: { $0.id == targetID }) {
                        // Deferred one runloop turn: the LazyVStack's rows
                        // for a freshly-opened long conversation aren't laid
                        // out yet on the very first task tick, and an
                        // immediate scrollTo here reliably lands short of
                        // the real target (same class of timing issue as
                        // the jump-to-latest button's own deferred retry).
                        DispatchQueue.main.async {
                            proxy.scrollTo(targetID, anchor: .center)
                        }
                        highlightedMessageID = targetID
                        highlightClearTask = Task {
                            try? await Task.sleep(for: .seconds(2))
                            guard !Task.isCancelled else { return }
                            highlightedMessageID = nil
                        }
                    } else if let unreadID = firstUnreadMessageID(in: displayedMessages) {
                        newMessagesDividerID = unreadID
                        proxy.scrollTo(unreadID, anchor: .top)
                    } else if let last = displayedMessages.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }

                    hasPositionedInitialMessages = true
                    // Let the newly selected conversation render and accept
                    // focus before SwiftData writes its unread-state batch.
                    // Saving this synchronously here delayed both channel
                    // navigation and the first keyboard presentation.
                    scheduleMarkThreadAsRead()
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
            if case .channel = thread {
                ToolbarItem(placement: .secondaryAction) {
                    Button(showWeatherPostsOnly ? "Show All Messages" : "Weather Posts Only", systemImage: "cloud.sun") {
                        showWeatherPostsOnly.toggle()
                    }
                }
            }
            if threadMessages.contains(where: \.isKeywordFiltered) {
                ToolbarItem(placement: .secondaryAction) {
                    Button(showKeywordFilteredMessages ? "Hide Filtered Messages" : "Show Filtered Messages", systemImage: "line.3.horizontal.decrease.circle") {
                        showKeywordFilteredMessages.toggle()
                    }
                }
            }
            if !scheduledMessages.isEmpty {
                ToolbarItem(placement: .secondaryAction) {
                    Button("\(scheduledMessages.count) Scheduled", systemImage: "clock.badge") {
                        showingScheduledMessages = true
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Search in Conversation", systemImage: "magnifyingglass") {
                    withAnimation { isSearchingInChat.toggle() }
                    if isSearchingInChat {
                        chatSearchFieldFocused = true
                    } else {
                        chatSearchText = ""
                        clearHighlight()
                    }
                }
            }
            if case let .channel(channel) = thread {
                ToolbarItem(placement: .secondaryAction) {
                    // All / Mentions Only / Mute for this channel. Mentions
                    // Only notifies only when a message names this node.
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
            }
            ToolbarItem(placement: .secondaryAction) {
                Button {
                    catchMeUp()
                } label: {
                    // A toolbar item this size normally renders icon-only,
                    // so the "Catching Up…" text alone was never actually
                    // visible — swapping the icon itself for a spinner is
                    // the part a person can actually see while it runs.
                    if isCatchingUp {
                        Label {
                            Text("Catching Up…")
                        } icon: {
                            ProgressView()
                        }
                    } else {
                        Label("Catch Me Up", systemImage: "sparkles")
                    }
                }
                .disabled(unreadSnapshotIDs.isEmpty || isCatchingUp)
            }
            ToolbarItem(placement: .secondaryAction) {
                Menu {
                    Button("Prepare Text Transcript") {
                        exportedTextURL = ConversationExporter.writePlainTextFile(title: thread.title, lines: exportLines)
                        actionToast.show(exportedTextURL != nil ? "Text ready — tap Share" : "Nothing to export")
                    }
                    if let exportedTextURL {
                        ShareLink("Share Text Transcript", item: exportedTextURL)
                    }
                    Button("Prepare PDF Transcript") {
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
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onChange(of: messages.count) { _, _ in scheduleMarkThreadAsRead() }
        .onDisappear {
            // scheduleMarkThreadAsRead() debounces by cancelling any
            // pending 500ms mark-as-read task and starting a fresh one
            // every time messages.count changes — deliberate, so a burst
            // of incoming messages doesn't trigger one SwiftData save per
            // message. But in a genuinely busy channel, messages can keep
            // arriving faster than every 500ms for as long as this view is
            // open, so that pending task can keep getting cancelled and
            // rescheduled without EVER actually running while the user is
            // present. Leaving without that safety net meant isRead was
            // never flipped for anything seen during the visit, so the
            // unread divider reappeared at the same stale position next
            // time — confirmed live: "the unread marker hasn't moved."
            // Run it unconditionally on exit so leaving the chat always
            // commits whatever was visible, regardless of how the debounce
            // left things.
            readPersistenceTask?.cancel()
            markThreadAsRead()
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
        .sheet(item: $catchMeUpResult) { result in
            CatchMeUpView(text: result.text)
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
            HStack {
            if case .channel = thread {
                PhotosPicker(selection: $photoPickerItem, matching: .images) {
                    Image(systemName: "photo")
                }
                .accessibilityLabel("Attach photo")
                .onChange(of: photoPickerItem) { _, item in
                    Task {
                        guard let item, let data = try? await item.loadTransferable(type: Data.self),
                              let image = PlatformImage(data: data) else { return }
                        if case let .channel(channel) = thread {
                            services.messaging.sendImage(image, toChannel: channel.index)
                        }
                        photoPickerItem = nil
                    }
                }
            }
            ChatComposer(
                contacts: allContacts,
                deviceProfileID: connection.profileID,
                threadID: thread.threadID,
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
            )
            }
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

    private func markThreadAsRead() {
        var changed = false
        // Outgoing rows are never unread notifications. Marking them on
        // entry needlessly rewrote an entire long conversation and delayed
        // the composer while SwiftData saved the changes.
        for message in threadMessages where !message.isOutgoing && !message.isRead {
            message.isRead = true
            changed = true
        }
        if changed {
            try? modelContext.save()
            services.messaging.statusSurfaceDidChange()
        }
    }

    /// Saving a large unread batch is main-actor SwiftData work. Coalesce it
    /// behind the initial conversation transition so it cannot race the first
    /// keyboard animation, and avoid one save per incoming message burst.
    private func scheduleMarkThreadAsRead() {
        readPersistenceTask?.cancel()
        readPersistenceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            markThreadAsRead()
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

    /// The long-press "Reply" action tags a message's sender in the compose
    /// field (`@Name `) rather than quoting the message text — MeshCore's payload is
    /// capped around 120 characters, so quoting even a short message back
    /// (the way MeshCore Open's "Reply to…" preview does) would eat into
    /// an already tight budget. Only makes sense for someone else's
    /// message; there is no Reply action on your own outgoing bubble. (A plain
    /// tap used to do this, which tagged people by accident.)
    private func tagSender(of message: PersistedMessage) {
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
            name = senderName(for: message)
                ?? message.peerPublicKeyHex.map { String($0.prefix(8)) }
                ?? Self.leadingCallsign(in: message.text)
        case let .room(room, _):
            name = message.isRoomAnnouncement
                ? room.advertisedName
                : message.roomAuthorPrefixHex.map { "Author \(String($0.prefix(8)))" }
        case let .direct(contact, peerHex):
            name = contact?.advertisedName ?? findContact(peerHex)?.advertisedName ?? String(peerHex.prefix(8))
        }
        guard let name else { return }
        // Matches the real-world mesh convention (confirmed live in the
        // Public channel: "@[KF4VE] yup, hearing you...") rather than a
        // bare "@Name" — square brackets let a multi-word handle like
        // "@[Woody Actual V4]" stay unambiguous about where the tag ends
        // and the reply text begins.
        composerMentionRequest = name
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
        guard let colonIndex = text.firstIndex(of: ":") else { return nil }
        let label = text[text.startIndex..<colonIndex].trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty, label.count <= 30, label.contains(where: { $0.isLetter }) else { return nil }
        return label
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
        var result = ""
        for part in parts {
            let candidate = result.isEmpty ? part : "\(result) | \(part)"
            guard MeshMessageLimits.byteCount(for: candidate) <= maxBytes else { break }
            result = candidate
        }
        return result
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
        services.messaging.retry(message) { hex in
            findContact(hex)
        }
        actionToast.show("Resending")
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
        if message.isOutgoing {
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
    private var exportLines: [ConversationExporter.Line] {
        threadMessages.map { message in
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

    /// Backed by unreadSnapshotIDs, not a live isRead check — see that
    /// property's doc comment for why the live flag is already useless
    /// here by the time a person could act on this.
    private var unreadIncomingMessages: [PersistedMessage] {
        threadMessages.filter { !$0.isOutgoing && unreadSnapshotIDs.contains($0.id) }
    }

    /// Gathers the unread backlog and hands it to `MeshLogAnalysisService`,
    /// which returns a graceful "disabled in Settings" string rather than a
    /// summary if the person hasn't opted into on-device analysis —
    /// `catchMeUp()` itself has no separate on/off check of its own.
    private func catchMeUp() {
        let unread = unreadIncomingMessages
        guard !unread.isEmpty, !isCatchingUp else { return }
        let transcript = unread.map { message in
            "\(detailsSenderName(for: message)): \(message.imageData != nil ? "📷 Photo" : message.text)"
        }
        isCatchingUp = true
        actionToast.show("Catching you up…")
        Task {
            let summary = await MeshLogAnalysisService.shared.summarizeUnread(transcript: transcript)
            isCatchingUp = false
            catchMeUpResult = CatchMeUpResult(text: summary)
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
        Menu("React") {
            ForEach(["👍", "❤️", "😂", "😮", "😢", "🙏"], id: \.self) { emoji in
                Button(emoji) {
                    message.reactions.append(MessageReaction(emoji: emoji))
                    try? modelContext.save()
                }
            }
        }
    }
}

private struct CatchMeUpResult: Identifiable {
    let id = UUID()
    let text: String
}

/// Shown from ChatDetailView's "Catch Me Up" toolbar button. The text is
/// already whatever MeshLogAnalysisService decided to say — a real summary,
/// or (if on-device analysis is off, or Apple Intelligence isn't available)
/// a plain explanation of that — so this view just displays it.
private struct CatchMeUpView: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("Catch Me Up")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// "New Messages" separator shown above the first message that was unread
/// when the conversation opened. The anchor id is snapshotted (see
/// `newMessagesDividerID`), so it stays put for the whole visit even after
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
private struct ChatComposer: View {
    let contacts: [PersistedContact]
    let deviceProfileID: String
    let threadID: String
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

    @Environment(\.modelContext) private var modelContext
    @State private var draft = ""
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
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
                #if os(macOS)
                MacChatComposer(text: $draft, onSend: submit)
                    .frame(height: macComposerHeight)
                #else
                ChatMessageTextField(text: $draft, requestFocus: $requestedFocus, onSend: submit)
                #endif
                Text("\(MeshMessageLimits.byteCount(for: draft))/\(effectiveMaxTextBytes)")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(isOverLimit ? Color.accessibleError : Color.secondary)
                    .accessibilityLabel(
                        "\(MeshMessageLimits.byteCount(for: draft)) of \(effectiveMaxTextBytes) bytes used"
                    )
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
            if isOverLimit {
                Text("Message is too long to send over the mesh — trim it by \(MeshMessageLimits.byteCount(for: draft) - effectiveMaxTextBytes) bytes.")
                    .font(.caption2)
                    .foregroundStyle(Color.accessibleError)
            }
        }
        .sheet(isPresented: $showingCannedMessagesManager) {
            CannedMessagesManageView()
        }
        .sheet(isPresented: $showingMECPReportSheet) {
            SendMECPReportView(maxBytes: effectiveMaxTextBytes) { report in
                // Routed through the same submit path as an ordinary typed
                // message so it gets the same checks. Whatever the user had
                // already typed is kept: restored if the report isn't sent,
                // and put back after it is.
                let previousDraft = draft
                draft = report.encoded
                let sent = submit()
                draft = previousDraft
                return sent
            }
        }
        .sheet(isPresented: $showingScheduleSheet) {
            ScheduleMessageSheet(text: draft) { scheduledAt in
                modelContext.insert(ScheduledMessage(
                    deviceProfileID: deviceProfileID, threadID: threadID,
                    text: draft, scheduledAt: scheduledAt
                ))
                try? modelContext.save()
                draft = ""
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
            guard let name else { return }
            let prefix = "@[\(name)] "
            if !draft.hasPrefix(prefix) { draft = prefix + draft }
            mentionRequest = nil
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
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, isSendEnabled, MeshMessageLimits.byteCount(for: text) <= effectiveMaxTextBytes else { return false }
        guard onSend(text) else { return false }
        draft = ""
        sentCount += 1
        return true
    }
}

#if os(iOS)
/// Keeps keyboard focus local to the input control. When focus was owned by
/// ChatDetailView, tapping the composer invalidated the entire message
/// timeline before UIKit could present the keyboard.
private struct ChatMessageTextField: View {
    @Binding var text: String
    @Binding var requestFocus: Bool
    let onSend: () -> Bool
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("Message", text: $text, axis: .vertical)
            .modifier(ComposerTextFieldStyle())
            .lineLimit(1...5)
            .focused($isFocused)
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
        scrollView.borderType = .lineBorder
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
        if textView.string != text {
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

private final class ReturnSendingTextView: NSTextView {
    var onSend: (() -> Bool)?

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        let hasModifier = event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty == false
        if isReturn && !hasModifier {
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
