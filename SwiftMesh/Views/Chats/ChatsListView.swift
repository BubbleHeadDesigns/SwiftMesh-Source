//
//  ChatsListView.swift
//  SwiftMesh
//

import SwiftUI
import SwiftData
import MeshCore

struct ConversationSummary: Identifiable {
    enum Target {
        case direct(contact: PersistedContact?, peerHex: String)
        case room(contact: PersistedContact, roomHex: String)
        case channel(PersistedChannel)
    }
    var id: String { threadID }
    let threadID: String
    let target: Target
    let title: String
    let lastMessage: PersistedMessage?
    let unreadCount: Int
    let hasUnreadMention: Bool
    let isPinned: Bool
    let isArchived: Bool
}

/// The inbox filter chips under the chat list's search field.
enum InboxFilter: String, CaseIterable, Identifiable {
    case all, unread, mentions, favorites, direct, channels, rooms

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .all: "All"
        case .unread: "Unread"
        case .mentions: "Mentions"
        case .favorites: "Favorites"
        case .direct: "Direct"
        case .channels: "Channels"
        case .rooms: "Rooms"
        }
    }

    /// Favorites means pinned conversations plus direct/room chats with a
    /// contact marked Favorite — channels have no favorite flag of their own.
    func includes(_ summary: ConversationSummary) -> Bool {
        switch self {
        case .all: return true
        case .unread: return summary.unreadCount > 0
        case .mentions: return summary.hasUnreadMention
        case .favorites:
            if summary.isPinned { return true }
            switch summary.target {
            case let .direct(contact, _): return contact?.isFavorite ?? false
            case let .room(contact, _): return contact.isFavorite
            case .channel: return false
            }
        case .direct:
            if case .direct = summary.target { return true } else { return false }
        case .channels:
            if case .channel = summary.target { return true } else { return false }
        case .rooms:
            if case .room = summary.target { return true } else { return false }
        }
    }
}

private struct ConversationStats {
    var lastMessage: PersistedMessage?
    var unreadCount = 0
    var hasUnreadMention = false
    var matchesSearch = false
}

struct ChatsListView: View {
    let connection: DeviceConnection
    let services: DeviceServices
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private let actionToast = ActionToastCenter.shared

    @Query private var messages: [PersistedMessage]
    @Query private var channels: [PersistedChannel]
    @Query private var contacts: [PersistedContact]
    @Query private var conversationFlags: [ConversationFlag]

    @State private var searchText = ""
    @State private var showingArchived = false
    @AppStorage("chatsInboxFilter") private var inboxFilterRaw = InboxFilter.all.rawValue
    @State private var summaryPendingDeletion: ConversationSummary?
    @State private var channelPendingDeletion: PersistedChannel?
    @State private var showingNewChat = false
    @State private var showingChannels = false
    @State private var showingNotificationSettings = false
    @State private var showingGlobalSearch = false
    @State private var newChatContact: PersistedContact?
    @State private var selectedThreadID: String?
    @State private var activeSummary: ConversationSummary?
    @Environment(\.workspaceDetailSelection) private var detailSelection
    @FocusState private var searchFieldFocused: Bool

    init(connection: DeviceConnection, services: DeviceServices) {
        self.connection = connection
        self.services = services
        let profileID = connection.profileID
        _messages = Query(
            filter: #Predicate<PersistedMessage> { $0.deviceProfileID == profileID && $0.isDeletedLocally == false },
            sort: \.receivedAt, order: .reverse
        )
        _channels = Query(filter: #Predicate<PersistedChannel> { $0.deviceProfileID == profileID }, sort: \.index)
        _contacts = Query(filter: #Predicate<PersistedContact> { $0.deviceProfileID == profileID })
        _conversationFlags = Query(filter: #Predicate<ConversationFlag> { $0.deviceProfileID == profileID })
    }

    /// Cached because building it walks every message in the profile; as a
    /// computed property it re-ran on every body pass (sync progress, status
    /// changes, scrolling-triggered invalidations). Refreshed on appear, on
    /// search edits, and — debounced — when the store or its query results
    /// change.
    @State private var summaries: [ConversationSummary] = []
    @State private var hasLoadedSummaries = false
    @State private var summaryRefreshTask: Task<Void, Never>?

    private func refreshSummaries() {
        summaryRefreshTask?.cancel()
        summaries = makeSummaries()
        hasLoadedSummaries = true
        openPendingThread()
    }

    /// Opens a chat another screen asked for (e.g. a Dashboard card) before
    /// this list existed. See `WorkspaceNavigation`.
    private func openPendingThread() {
        guard let threadID = WorkspaceNavigation.takePendingThread(for: connection.profileID),
              let summary = summaries.first(where: { $0.threadID == threadID }) else { return }
        selectedThreadID = threadID
        activeSummary = summary
    }

    private func scheduleSummaryRefresh() {
        summaryRefreshTask?.cancel()
        summaryRefreshTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            summaries = makeSummaries()
            hasLoadedSummaries = true
            openPendingThread()
        }
    }

    private func makeSummaries() -> [ConversationSummary] {
        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        var statsByThread: [String: ConversationStats] = [:]
        for message in messages {
            // Keyword-filtered messages are hidden in the chat, so they
            // don't become the preview either (they're already read).
            if message.isKeywordFiltered { continue }
            let threadID = message.threadID
            var stats = statsByThread[threadID] ?? ConversationStats()
            // The query is newest-first, so the first message is the preview.
            if stats.lastMessage == nil { stats.lastMessage = message }
            if !message.isRead && !message.isOutgoing {
                stats.unreadCount += 1
                if message.isMention { stats.hasUnreadMention = true }
            }
            if !trimmedSearch.isEmpty, message.text.localizedCaseInsensitiveContains(trimmedSearch) {
                stats.matchesSearch = true
            }
            statsByThread[threadID] = stats
        }
        // Not uniqueKeys: one duplicate row would crash the whole chat list
        // (see ContactSyncService's dedupe comment for how duplicates arise).
        let contactsByPublicKey = Dictionary(contacts.map { ($0.publicKeyHex, $0) }, uniquingKeysWith: { a, b in
            a.lastModified >= b.lastModified ? a : b
        })
        let flagsByThread = Dictionary(conversationFlags.map { ($0.threadID, $0) }, uniquingKeysWith: { a, _ in a })

        var result: [ConversationSummary] = []
        for channel in channels {
            let threadID = "channel:\(channel.index)"
            let stats = statsByThread[threadID] ?? ConversationStats()
            let flag = flagsByThread[threadID]
            result.append(ConversationSummary(
                threadID: threadID, target: .channel(channel), title: channel.name,
                lastMessage: stats.lastMessage, unreadCount: stats.unreadCount,
                hasUnreadMention: stats.hasUnreadMention,
                isPinned: flag?.isPinned ?? false, isArchived: flag?.isArchived ?? false
            ))
        }
        let directThreadIDs = statsByThread.keys.filter { $0.hasPrefix("direct:") }
        for threadID in directThreadIDs {
            let peerHex = String(threadID.dropFirst("direct:".count))
            let contact = contactsByPublicKey[peerHex]
            let stats = statsByThread[threadID] ?? ConversationStats()
            let flag = flagsByThread[threadID]
            result.append(ConversationSummary(
                threadID: threadID, target: .direct(contact: contact, peerHex: peerHex),
                title: contact?.advertisedName ?? String(peerHex.prefix(8)),
                lastMessage: stats.lastMessage, unreadCount: stats.unreadCount,
                hasUnreadMention: stats.hasUnreadMention,
                isPinned: flag?.isPinned ?? false, isArchived: flag?.isArchived ?? false
            ))
        }
        let roomThreadIDs = statsByThread.keys.filter { $0.hasPrefix("room:") }
        for threadID in roomThreadIDs {
            let roomHex = String(threadID.dropFirst("room:".count))
            guard let room = contactsByPublicKey[roomHex], room.typeRawValue == ContactType.room.rawValue else { continue }
            let stats = statsByThread[threadID] ?? ConversationStats()
            let flag = flagsByThread[threadID]
            result.append(ConversationSummary(
                threadID: threadID, target: .room(contact: room, roomHex: roomHex), title: room.advertisedName,
                lastMessage: stats.lastMessage, unreadCount: stats.unreadCount,
                hasUnreadMention: stats.hasUnreadMention,
                isPinned: flag?.isPinned ?? false, isArchived: flag?.isArchived ?? false
            ))
        }
        // A saved Room Server is a conversation destination even before its
        // first sync post arrives. Unlike an ordinary contact, users should
        // not have to wait for history before opening a Room.
        let representedRoomHexes = Set(roomThreadIDs.map { String($0.dropFirst("room:".count)) })
        for room in contacts where room.typeRawValue == ContactType.room.rawValue && !representedRoomHexes.contains(room.publicKeyHex) {
            let threadID = "room:\(room.publicKeyHex)"
            let flag = flagsByThread[threadID]
            result.append(ConversationSummary(
                threadID: threadID,
                target: .room(contact: room, roomHex: room.publicKeyHex),
                title: room.advertisedName,
                lastMessage: nil,
                unreadCount: 0,
                hasUnreadMention: false,
                isPinned: flag?.isPinned ?? false, isArchived: flag?.isArchived ?? false
            ))
        }
        let searched = trimmedSearch.isEmpty ? result : result.filter { summary in
            summary.title.localizedCaseInsensitiveContains(trimmedSearch)
                || (statsByThread[summary.threadID]?.matchesSearch ?? false)
        }
        // Archived conversations are hidden from the main list entirely;
        // "Show Archived" swaps the list to show ONLY archived ones so they
        // can be found and unarchived, rather than mixing both states in
        // one view.
        let inboxFilter = InboxFilter(rawValue: inboxFilterRaw) ?? .all
        let filtered = searched.filter { $0.isArchived == showingArchived && inboxFilter.includes($0) }
        return filtered.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.isPinned, rhs.isPinned {
                let lhsPinnedAt = flagsByThread[lhs.threadID]?.pinnedAt ?? .distantPast
                let rhsPinnedAt = flagsByThread[rhs.threadID]?.pinnedAt ?? .distantPast
                if lhsPinnedAt != rhsPinnedAt { return lhsPinnedAt > rhsPinnedAt }
            }
            return (lhs.lastMessage?.receivedAt ?? .distantPast) > (rhs.lastMessage?.receivedAt ?? .distantPast)
        }
    }

    var body: some View {
        #if os(macOS)
        HSplitView {
            listContent
                .frame(minWidth: 240, idealWidth: 290, maxWidth: 340)
            conversationDetail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 640, maxWidth: .infinity, maxHeight: .infinity)
        #else
        // See PlatformIdiom.swift for why this branches on
        // wantsSidebarStyle rather than #if os(macOS). The three-column
        // layout is checked before the size class: inside a split-view column the
        // list's own size class is compact, so it took itself for a phone
        // and pushed the open conversation into the list column (seen on the
        // unfolded Duo).
        if let detailSelection {
            // Three-column layout (iPad, the unfolded iPhone Duo; see
            // WorkspaceDetailPanes): RootView shows the open
            // conversation in its own column beside this list.
            NavigationStack { listContent }
                .onChange(of: activeSummary?.threadID, initial: true) { detailSelection.conversation = activeSummary }
                .onChange(of: newChatContact?.id, initial: true) { detailSelection.newChatContact = newChatContact }
        } else if PlatformIdiom.wantsSidebarStyle(horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass) {
            // Push navigation fails in this layout (PlatformIdiom.swift),
            // so the conversation opens in a sheet.
            NavigationStack {
                listContent
                    .sheet(item: $newChatContact) { contact in
                        ChatDetailView(connection: connection, services: services, thread: .direct(contact: contact, peerHex: contact.publicKeyHex))
                    }
                    .sheet(item: $activeSummary) { summary in
                        destination(for: summary)
                    }
            }
        } else {
            NavigationStack {
                listContent
                    .navigationDestination(item: $newChatContact) { contact in
                        ChatDetailView(connection: connection, services: services, thread: .direct(contact: contact, peerHex: contact.publicKeyHex))
                    }
                    .navigationDestination(item: $selectedThreadID) { threadID in
                        if let activeSummary, activeSummary.threadID == threadID {
                            destination(for: activeSummary)
                        } else {
                            ContentUnavailableView("Conversation unavailable", systemImage: "bubble.left.and.bubble.right")
                        }
                    }
            }
        }
        #endif
    }

    /// The right-hand side of the side-by-side layouts: a chat just started
    /// from New Direct Message, else the selected conversation.
    @ViewBuilder
    private var conversationDetail: some View {
        if let newChatContact {
            ChatDetailView(connection: connection, services: services, thread: .direct(contact: newChatContact, peerHex: newChatContact.publicKeyHex))
                .id("new:\(newChatContact.publicKeyHex)")
        } else if let activeSummary {
            destination(for: activeSummary)
        } else {
            ContentUnavailableView(
                "Select a conversation",
                systemImage: "bubble.left.and.bubble.right",
                description: Text("Choose a chat to read messages or compose a new one.")
            )
        }
    }

    private var chatsSearchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search messages", text: $searchText)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .focused($searchFieldFocused)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var inboxFilterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            InboxChipsContainer {
                HStack(spacing: 6) {
                    ForEach(InboxFilter.allCases) { filter in
                        let isSelected = filter.rawValue == inboxFilterRaw
                        Button {
                            withAnimation(.snappy) { inboxFilterRaw = filter.rawValue }
                            refreshSummaries()
                        } label: {
                            Text(filter.title)
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                                .modifier(InboxChipBackground(isSelected: isSelected))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 8)
            }
        }
    }

    // Split in three: as one expression, the list and its long modifier
    // chain grew past what the type checker can handle in reasonable time.
    private var listContent: some View {
            listWithRefreshTriggers
            .confirmationDialog(
                "Delete this chat?",
                isPresented: Binding(
                    get: { summaryPendingDeletion != nil },
                    set: { if !$0 { summaryPendingDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete Local Chat History", role: .destructive) {
                    deletePendingChat()
                }
                Button("Cancel", role: .cancel) { summaryPendingDeletion = nil }
            } message: {
                Text("This removes this conversation from this device only. It does not delete messages from the mesh or other devices.")
            }
            .confirmationDialog(
                "Delete \(channelPendingDeletion?.name ?? "")?",
                isPresented: Binding(
                    get: { channelPendingDeletion != nil },
                    set: { if !$0 { channelPendingDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete Channel From Node", role: .destructive) {
                    deletePendingChannel()
                }
                Button("Cancel", role: .cancel) { channelPendingDeletion = nil }
            } message: {
                Text("This clears the channel from the paired companion node and removes its local history. Other mesh users are not affected.")
            }
            .onAppear { cleanupOrphanChannelMessages() }
    }

    private var listWithRefreshTriggers: some View {
            listStack
            .onAppear { refreshSummaries() }
            .onChange(of: searchText) { _, _ in refreshSummaries() }
            .onChange(of: messages.count) { _, _ in scheduleSummaryRefresh() }
            .onChange(of: channels.count) { _, _ in scheduleSummaryRefresh() }
            .onChange(of: contacts.count) { _, _ in scheduleSummaryRefresh() }
            .onChange(of: conversationFlags.count) { _, _ in scheduleSummaryRefresh() }
            // Only saves that can change a row: every save used to re-run
            // the whole aggregation, including heatmap and telemetry ones.
            .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { note in
                if note.touchesSavedEntities(["PersistedMessage", "ConversationFlag", "PersistedChannel", "PersistedContact", "MutedPeer"]) {
                    scheduleSummaryRefresh()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .swiftMeshNewChat)) { _ in showingNewChat = true }
            .onReceive(NotificationCenter.default.publisher(for: .swiftMeshFocusSearch)) { _ in searchFieldFocused = true }
            .onReceive(NotificationCenter.default.publisher(for: .swiftMeshNavigateToThread)) { notification in
                guard let info = notification.object as? MessageNotificationInfo,
                      info.deviceProfileID == connection.profileID else { return }
                selectedThreadID = info.threadID
                activeSummary = summaries.first { $0.threadID == info.threadID }
            }
    }

    private var listStack: some View {
            // Evaluate the O(messages) aggregation once per render. As a
            // computed property it was re-run by each consumer below (list
            // rows, empty overlay, toolbar enablement) on every body pass.
            let selectedSummary = selectedThreadID.flatMap { threadID in
                summaries.first { $0.threadID == threadID }
            }
            return VStack(spacing: 0) {
                // Pinned above the list, not inside it, so it stays visible
                // while scrolling — an in-list Section (the previous
                // approach) scrolled away with the rest of the content like
                // any other row. Still a manual field, not .searchable(_:):
                // current iOS renders .searchable in the bottom toolbar on
                // iPhone and the macOS split pane gives it no toolbar
                // context, so the system placement read as "no search".
                // Searches names AND message text (the summaries
                // aggregation already computes matchesSearch per thread).
                chatsSearchField
                inboxFilterChips
                Divider()
                List {
                Section {
                if hasLoadedSummaries, summaries.isEmpty, inboxFilterRaw != InboxFilter.all.rawValue {
                    Text("No chats match this filter.")
                        .foregroundStyle(.secondary)
                }
                ForEach(summaries) { summary in
                // A Button + selection-state row instead of a plain
                // NavigationLink, so the same state drives either a sheet
                // or a real push above — see PlatformIdiom.swift.
                Button {
                    newChatContact = nil
                    selectedThreadID = summary.threadID
                    activeSummary = summary
                } label: {
                    ConversationRow(summary: summary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(summary.isPinned ? "Unpin" : "Pin", systemImage: summary.isPinned ? "pin.slash" : "pin") {
                        setPinned(summary, pinned: !summary.isPinned)
                    }
                    Button(summary.isArchived ? "Unarchive" : "Archive", systemImage: summary.isArchived ? "tray.and.arrow.up" : "archivebox") {
                        setArchived(summary, archived: !summary.isArchived)
                    }
                    switch summary.target {
                    case let .channel(channel):
                        Picker(selection: Binding(
                            get: { channel.notificationLevel },
                            set: { setChannelNotificationLevel(channel, to: $0) }
                        )) {
                            ForEach(ConversationNotificationLevel.allCases) { level in
                                Label(level.title, systemImage: level.systemImage).tag(level)
                            }
                        } label: {
                            Label("Notifications", systemImage: channel.notificationLevel.systemImage)
                        }
                        .pickerStyle(.menu)
                        Button("Delete Channel", systemImage: "trash", role: .destructive) {
                            channelPendingDeletion = channel
                        }
                    case .direct, .room:
                        Button("Delete Chat", role: .destructive) {
                            summaryPendingDeletion = summary
                        }
                    }
                }
                }
                }
            }
            #if os(iOS)
            // Explicit: in a split view's list column the default turns
            // plain, and the rows lost their cards.
            .listStyle(.insetGrouped)
            #endif
            .meshScreenBackground()
            .scrollsToTopOnTabSelection()
            .keepsNavigationBarVisible()
            // Pull to refresh: fetch anything queued on the node and
            // re-read its channel table.
            .refreshable {
                guard let session = connection.currentSession else {
                    actionToast.show("Not connected")
                    return
                }
                await session.requestMessageDrain()
                await services.channels.refresh(session: session, deviceProfileID: connection.profileID)
            }
            .navigationTitle(showingArchived ? "Archived" : "Chats")
            #if os(iOS)
            // Large-title mode reserves its own title block below the nav
            // bar row — fine when the nav bar sits right under the status
            // bar, but this NavigationStack is nested below the custom
            // ConnectionStatusBar (RootView.swift), so the two stacked on
            // top of each other left a large dead gap before any content.
            // Confirmed live via screenshot. Inline matches every other
            // screen in the app (see the convention throughout this file's
            // sibling views) and collapses that extra block.
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("New Direct Message", systemImage: "person") { showingNewChat = true }
                        Button("Manage Channels", systemImage: "number") { showingChannels = true }
                    } label: {
                        Label("New", systemImage: "square.and.pencil")
                    }
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button("Search All Messages", systemImage: "magnifyingglass") {
                        showingGlobalSearch = true
                    }
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button("Notifications", systemImage: "bell") {
                        showingNotificationSettings = true
                    }
                    .disabled(selectedSummary == nil)
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button(showingArchived ? "Show Chats" : "Show Archived", systemImage: showingArchived ? "bubble.left.and.bubble.right" : "archivebox") {
                        showingArchived.toggle()
                        refreshSummaries()
                    }
                }
            }
            .overlay {
                // Only for a genuinely empty inbox. With the search field
                // now inside the list, showing this for an empty SEARCH
                // result would cover the field and lock the user out of
                // clearing their query.
                // Same for an empty FILTER result: the overlay would cover
                // the chips; that case gets an in-list row instead.
                if hasLoadedSummaries, summaries.isEmpty, inboxFilterRaw == InboxFilter.all.rawValue,
                   searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if showingArchived {
                        ContentUnavailableView("No archived chats", systemImage: "archivebox", description: Text("Conversations you archive appear here."))
                    } else {
                        ContentUnavailableView {
                            VStack(spacing: 12) {
                                MeshIllustration(size: 100)
                                Text("No chats yet").font(.title2.bold())
                            }
                        } description: {
                            Text("Start a direct message or join a channel.")
                        }
                    }
                }
            }
            .sheet(isPresented: $showingNewChat) {
                NewChatView(connection: connection, services: services) { contact in
                    newChatContact = contact
                }
            }
            .sheet(isPresented: $showingChannels) {
                ChannelsManageView(connection: connection, services: services)
            }
            .sheet(isPresented: $showingGlobalSearch) {
                GlobalSearchView(connection: connection, services: services)
            }
            .sheet(isPresented: $showingNotificationSettings) {
                if let selectedSummary {
                    ConversationNotificationSettings(
                        deviceProfileID: connection.profileID,
                        summary: selectedSummary
                    )
                }
            }
            }
    }

    private func cleanupOrphanChannelMessages() {
        // Messages whose channelIndex doesn't match any active PersistedChannel
        // are orphans left by a previous bug where the !bool #Predicate in
        // deletePendingChannel() returned no results, so messages were never
        // marked isDeletedLocally = true when their channel was removed.
        //
        // A one-time repair, so it runs once per device, not on every appear
        // (every tab switch on iPhone): run repeatedly it permanently hid
        // the history of any channel whose PersistedChannel was momentarily
        // missing (e.g. a slot the channel sync gave up on until the next
        // connect). It also waits until at least one channel is known, so an
        // empty list before the first sync can't wipe everything.
        let doneKey = "didCleanupOrphanChannelMessages.\(connection.profileID)"
        guard !UserDefaults.standard.bool(forKey: doneKey), !channels.isEmpty else { return }
        UserDefaults.standard.set(true, forKey: doneKey)
        let activeIndices = Set(channels.map(\.index))
        var changed = false
        for message in messages {
            guard let idx = message.channelIndex, !activeIndices.contains(idx) else { continue }
            message.isDeletedLocally = true
            changed = true
        }
        if changed { try? modelContext.save() }
    }

    private func deletePendingChat() {
        guard let summary = summaryPendingDeletion else { return }
        for message in messages where message.threadID == summary.threadID {
            message.isDeletedLocally = true
        }
        try? modelContext.save()
        if selectedThreadID == summary.threadID {
            selectedThreadID = nil
            activeSummary = nil
        }
        summaryPendingDeletion = nil
    }

    private func setChannelNotificationLevel(_ channel: PersistedChannel, to level: ConversationNotificationLevel) {
        channel.notificationLevel = level
        try? modelContext.save()
        actionToast.show(level.confirmation(for: channel.name))
    }

    /// Shared by Pin/Unpin and Archive/Unarchive — both toggle one of two
    /// booleans on a lazily-created `ConversationFlag` row keyed by
    /// threadID, same lazy-creation pattern `MutedPeer` already uses for
    /// DM/Room mute state.
    private func conversationFlag(for threadID: String) -> ConversationFlag {
        let profileID = connection.profileID
        let recordID = "\(profileID):\(threadID)"
        let descriptor = FetchDescriptor<ConversationFlag>(predicate: #Predicate { $0.id == recordID })
        if let existing = try? modelContext.fetch(descriptor).first {
            return existing
        }
        let flag = ConversationFlag(deviceProfileID: profileID, threadID: threadID)
        modelContext.insert(flag)
        return flag
    }

    private func setPinned(_ summary: ConversationSummary, pinned: Bool) {
        let flag = conversationFlag(for: summary.threadID)
        flag.isPinned = pinned
        flag.pinnedAt = pinned ? .now : nil
        try? modelContext.save()
        actionToast.show(pinned ? "\(summary.title) pinned" : "\(summary.title) unpinned")
    }

    private func setArchived(_ summary: ConversationSummary, archived: Bool) {
        let flag = conversationFlag(for: summary.threadID)
        flag.isArchived = archived
        try? modelContext.save()
        actionToast.show(archived ? "\(summary.title) archived" : "\(summary.title) unarchived")
    }

    private func deletePendingChannel() {
        guard let channel = channelPendingDeletion else { return }
        channelPendingDeletion = nil
        Task {
            guard let session = connection.currentSession, connection.state == .connected else {
                actionToast.show("Connect to the companion before deleting \(channel.name)")
                return
            }
            do {
                try await session.setChannel(index: channel.index, name: "", secret: Data(repeating: 0, count: 16))
                let index = channel.index
                let name = channel.name
                // Channel slot indices get reused once cleared, so history,
                // pin/archive flags and sender filters must go too.
                ChannelLocalCleanup.forget(channel, in: modelContext)
                if selectedThreadID == "channel:\(index)" {
                    selectedThreadID = nil
                    activeSummary = nil
                }
                actionToast.show("\(name) deleted from companion")
            } catch {
                actionToast.show("Could not delete \(channel.name): \(error.localizedDescription)")
            }
        }
    }

    /// `.id(threadID)` gives each conversation its own view identity. In the
    /// macOS/iPad split view, switching between two chats of the same kind
    /// otherwise reused one ChatDetailView, so the second chat inherited the
    /// first one's @State (draft, pending bubbles, scroll position) and the
    /// macOS composer kept sending into the first chat.
    @ViewBuilder
    private func destination(for summary: ConversationSummary) -> some View {
        Group {
            switch summary.target {
            case let .direct(contact, peerHex):
                ChatDetailView(connection: connection, services: services, thread: .direct(contact: contact, peerHex: peerHex))
            case let .room(contact, roomHex):
                ChatDetailView(connection: connection, services: services, thread: .room(contact: contact, roomHex: roomHex))
            case let .channel(channel):
                ChatDetailView(connection: connection, services: services, thread: .channel(channel))
            }
        }
        .id(summary.threadID)
    }
}

private struct ConversationNotificationSettings: View {
    let deviceProfileID: String
    let summary: ConversationSummary

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var level = ConversationNotificationLevel.all

    private var availableLevels: [ConversationNotificationLevel] {
        switch summary.target {
        case .channel, .room:
            // Room posts run the same name-mention scan channel messages do
            // (see MessagingCenter.handleIncomingRoom) — Mentions Only is a
            // real, honored option here, not channel-exclusive.
            ConversationNotificationLevel.allCases
        case .direct:
            // A DM has no "mention" concept — every message is already
            // addressed to you, so Mentions Only would be indistinguishable
            // from All.
            [.all, .mute]
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Notifications for \(summary.title)") {
                    Picker("Notify me about", selection: $level) {
                        ForEach(availableLevels) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Notifications")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                        dismiss()
                    }
                }
            }
            .task { load() }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 240)
        #endif
    }

    private var description: String {
        switch level {
        case .all: "Show a notification for every new message in this conversation."
        case .mentions: "Show a notification only when a message mentions this node's name."
        case .mute: "Keep messages in the conversation, but do not notify."
        }
    }

    private func load() {
        switch summary.target {
        case let .channel(channel):
            level = ConversationNotificationLevel(rawValue: channel.notificationLevelRawValue)
                ?? (channel.isMuted ? .mute : .all)
        case let .direct(_, peerHex):
            let recordID = "\(deviceProfileID):\(peerHex)"
            let descriptor = FetchDescriptor<MutedPeer>(predicate: #Predicate { $0.id == recordID })
            if let record = try? modelContext.fetch(descriptor).first {
                level = ConversationNotificationLevel(rawValue: record.notificationLevelRawValue) ?? .mute
            }
        case let .room(_, roomHex):
            let recordID = "\(deviceProfileID):\(roomHex)"
            let descriptor = FetchDescriptor<MutedPeer>(predicate: #Predicate { $0.id == recordID })
            if let record = try? modelContext.fetch(descriptor).first {
                level = ConversationNotificationLevel(rawValue: record.notificationLevelRawValue) ?? .mute
            }
        }
    }

    private func save() {
        switch summary.target {
        case let .channel(channel):
            channel.notificationLevelRawValue = level.rawValue
            channel.isMuted = level == .mute
        case let .direct(_, peerHex):
            let recordID = "\(deviceProfileID):\(peerHex)"
            let descriptor = FetchDescriptor<MutedPeer>(predicate: #Predicate { $0.id == recordID })
            let existing = try? modelContext.fetch(descriptor).first
            if level == .mute {
                if let existing {
                    existing.notificationLevelRawValue = ConversationNotificationLevel.mute.rawValue
                } else {
                    modelContext.insert(MutedPeer(deviceProfileID: deviceProfileID, peerPublicKeyHex: peerHex))
                }
            } else if let existing {
                modelContext.delete(existing)
            }
        case let .room(_, roomHex):
            let recordID = "\(deviceProfileID):\(roomHex)"
            let descriptor = FetchDescriptor<MutedPeer>(predicate: #Predicate { $0.id == recordID })
            let existing = try? modelContext.fetch(descriptor).first
            if level == .mute {
                if let existing {
                    existing.notificationLevelRawValue = ConversationNotificationLevel.mute.rawValue
                } else {
                    modelContext.insert(MutedPeer(deviceProfileID: deviceProfileID, peerPublicKeyHex: roomHex))
                }
            } else if let existing {
                modelContext.delete(existing)
            }
        }
        try? modelContext.save()
    }
}

struct ConversationRow: View {
    let summary: ConversationSummary

    var body: some View {
        #if os(macOS)
        HStack(spacing: 8) {
            leadingAvatar(size: 26)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(summary.title)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if summary.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Pinned")
                    }
                    if summary.hasUnreadMention {
                        Image(systemName: "at.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .accessibilityLabel("Mentions you")
                    }
                    if let channelLevel {
                        Image(systemName: channelLevel.rowSymbol)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .help(channelLevel.rowLabel)
                            .accessibilityLabel(channelLevel.rowLabel)
                    }
                }
                if let last = summary.lastMessage {
                    Text(last.imageData != nil ? "Photo" : last.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 3) {
                if let date = summary.lastMessage?.receivedAt {
                    Text(date, style: .time)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if summary.unreadCount > 0 {
                    Text("\(summary.unreadCount)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(unreadBadgeStyle, in: Capsule())
                        .accessibilityLabel(unreadAccessibilityLabel(summary))
                }
            }
        }
        .padding(.vertical, 2)
        #else
        HStack(spacing: 14) {
            leadingAvatar(size: 54)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(summary.title)
                        .font(summary.unreadCount > 0 ? .headline : .body.weight(.semibold))
                        .lineLimit(1)
                    if summary.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .accessibilityLabel("Pinned")
                    }
                    if summary.hasUnreadMention {
                        Image(systemName: "at.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .accessibilityLabel("Mentions you")
                    }
                    if let channelLevel {
                        Image(systemName: channelLevel.rowSymbol)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help(channelLevel.rowLabel)
                            .accessibilityLabel(channelLevel.rowLabel)
                    }
                    Spacer(minLength: 6)
                    if let date = summary.lastMessage?.receivedAt {
                        Text(date, style: .time)
                            .font(summary.unreadCount > 0 ? .caption.weight(.semibold) : .caption)
                            .foregroundStyle(summary.unreadCount > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    if let last = summary.lastMessage {
                        Text(last.imageData != nil ? "📷 Photo" : last.text)
                            .font(.subheadline)
                            .foregroundStyle(summary.unreadCount > 0 ? .primary : .secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if summary.unreadCount > 0 {
                        Text("\(summary.unreadCount)")
                            .font(.caption.bold())
                            .contentTransition(.numericText())
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .frame(minWidth: 24)
                            .background(unreadBadgeStyle, in: Capsule())
                            .foregroundStyle(.white)
                            .accessibilityLabel(unreadAccessibilityLabel(summary))
                    }
                }
            }
            .animation(.snappy, value: summary.unreadCount)
        }
        .padding(.vertical, 6)
        #endif
    }

    private func leadingAvatar(size: CGFloat) -> some View {
        ConversationAvatar(kind: avatarKind, size: size, showsKindBadge: size > 30)
    }

    private var avatarKind: ConversationAvatar.Kind {
        switch summary.target {
        case let .direct(contact, _): .direct(contact)
        case let .room(contact, _): .room(contact)
        case let .channel(channel): .channel(name: channel.name)
        }
    }

    /// Every channel row shows its notification level, so All, Mentions
    /// Only and Muted channels can be told apart at a glance.
    private var channelLevel: ConversationNotificationLevel? {
        guard case let .channel(channel) = summary.target else { return nil }
        return channel.notificationLevel
    }

    /// Orange when a message mentions you; grey on a muted or Mentions
    /// Only channel, whose other unread messages don't notify; otherwise
    /// the tint.
    private var unreadBadgeStyle: AnyShapeStyle {
        if summary.hasUnreadMention { return AnyShapeStyle(Color.orange) }
        if let channelLevel, channelLevel != .all { return AnyShapeStyle(Color.gray) }
        return AnyShapeStyle(.tint)
    }
}

/// VoiceOver reads the unread badge as a phrase, not a bare number.
fileprivate func unreadAccessibilityLabel(_ summary: ConversationSummary) -> String {
    let count = summary.unreadCount
    let base = count == 1 ? "1 unread message" : "\(count) unread messages"
    return summary.hasUnreadMention ? base + ", including a mention" : base
}

/// Liquid Glass chips on iOS/macOS 26 (one container so neighbouring
/// chips blend as they move); the plain capsules they had before elsewhere.
private struct InboxChipsContainer<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        if #available(iOS 26, macOS 26, *) {
            GlassEffectContainer(spacing: 6) { content }
        } else {
            content
        }
    }
}

private struct InboxChipBackground: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *) {
            content.glassEffect(isSelected ? .regular.tint(.accentColor).interactive() : .regular.interactive(), in: Capsule())
        } else {
            content.background(isSelected ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
        }
    }
}
