//
//  ContactsListView.swift
//  SwiftMesh
//

import SwiftUI
import SwiftData
import MeshCore
import UniformTypeIdentifiers

enum ContactsLayout: String, CaseIterable, Identifiable {
    case list, cards

    var id: String { rawValue }
    var title: LocalizedStringResource { self == .list ? "List" : "Cards" }
    var systemImage: String { self == .list ? "list.bullet" : "square.grid.2x2" }
}

enum ContactSortOrder: String, CaseIterable {
    case name = "Name"
    case recentlySeen = "Recently Seen"
    case type = "Type"
}

enum ContactTypeFilter: String, CaseIterable {
    case all = "All"
    case repeaters = "Repeaters"
    case rooms = "Room Servers"
    case contacts = "Contacts"
    case favorites = "Favorites"
    case blocked = "Blocked"
}

struct ContactsListView: View {
    let connection: DeviceConnection
    let services: DeviceServices

    @Query private var contacts: [PersistedContact]
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var search = ""
    @State private var sortOrder: ContactSortOrder = .name
    @State private var contactTypeFilter: ContactTypeFilter = .all
    @State private var showBlocked = false
    @State private var showingImport = false
    @State private var showingAddManual = false
    @State private var showingStaleContacts = false
    @State private var isSelecting = false
    @State private var selectedContactIDs: Set<PersistedContact.ID> = []
    @State private var confirmingRemoveSelected = false
    @State private var isApplyingBulkAction = false
    @State private var isSyncing = false
    @State private var refreshError: String?
    @State private var selectedContactDetails: PersistedContact?
    @Environment(\.workspaceDetailSelection) private var detailSelection
    @State private var selectedChatContact: PersistedContact?
    @State private var cachedFilteredAndSorted: [PersistedContact] = []
    /// The node's auto-add rules, to explain why each pending contact wasn't
    /// added automatically.
    @State private var autoAddConfig: AutoAddConfig?
    @State private var contactListExport: ContactListTSVDocument?
    @Query private var groups: [ContactGroup]
    /// Group filter, by ContactGroup id. Empty = all contacts.
    @State private var selectedGroupID = ""
    @State private var showingGroups = false
    @AppStorage("contactsLayout") private var layoutRaw = ContactsLayout.list.rawValue

    init(connection: DeviceConnection, services: DeviceServices) {
        self.connection = connection
        self.services = services
        let profileID = connection.profileID
        _contacts = Query(filter: #Predicate<PersistedContact> { $0.deviceProfileID == profileID })
        _groups = Query(filter: #Predicate<ContactGroup> { $0.deviceProfileID == profileID }, sort: \.name)
    }

    private var layout: ContactsLayout { ContactsLayout(rawValue: layoutRaw) ?? .list }

    private var selectedGroup: ContactGroup? {
        groups.first { $0.id.uuidString == selectedGroupID }
    }

    private func makeFilteredAndSortedContacts() -> [PersistedContact] {
        let includeBlocked = showBlocked || contactTypeFilter == .blocked
        var list = contacts.filter {
            !isGroupChannelRecord($0) && (includeBlocked || !$0.isBlocked)
        }
        if contactTypeFilter != .all {
            list = list.filter { matchesFilter($0) }
        }
        if !search.isEmpty {
            list = list.filter { $0.advertisedName.localizedCaseInsensitiveContains(search) }
        }
        if let selectedGroup {
            list = list.filter { selectedGroup.contains($0) }
        }
        switch sortOrder {
        case .name:
            list.sort { $0.advertisedName.localizedCaseInsensitiveCompare($1.advertisedName) == .orderedAscending }
        case .recentlySeen:
            list.sort { $0.lastAdvertisement > $1.lastAdvertisement }
        case .type:
            list.sort { $0.typeRawValue == $1.typeRawValue
                ? $0.advertisedName < $1.advertisedName
                : $0.typeRawValue < $1.typeRawValue }
        }
        // Pinned/favorites float to the top regardless of sort.
        let pinned = list.filter { $0.pinnedAt != nil || $0.isFavorite }
        let rest = list.filter { $0.pinnedAt == nil && !$0.isFavorite }
        return pinned + rest
    }

    private func refreshFilteredAndSortedContacts() {
        cachedFilteredAndSorted = makeFilteredAndSortedContacts()
        filteredRevision &+= 1
    }

    /// Bumped with each refresh, so the selection trim below compares one
    /// Int per render instead of rebuilding an array of every visible id.
    @State private var filteredRevision = 0

    private func matchesFilter(_ contact: PersistedContact) -> Bool {
        switch contactTypeFilter {
        case .all:
            return true
        case .repeaters:
            return contact.typeRawValue == ContactType.repeater.rawValue
        case .rooms:
            return contact.typeRawValue == ContactType.room.rawValue
        case .contacts:
            return contact.typeRawValue == ContactType.chat.rawValue
        case .favorites:
            return contact.isFavorite
        case .blocked:
            return contact.isBlocked
        }
    }

    /// Hashtag names identify channel/group conversations, not addressable
    /// companion nodes. Channels are rendered by ChatsListView from their
    /// PersistedChannel records instead of as contact rows.
    private func isGroupChannelRecord(_ contact: PersistedContact) -> Bool {
        contact.advertisedName.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#")
    }

    var body: some View {
        #if os(macOS)
        HSplitView {
            listContent
                .frame(minWidth: 260, idealWidth: 300, maxWidth: 360)
            contactsDetail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 680, maxWidth: .infinity, maxHeight: .infinity)
        #else
        // See PlatformIdiom.swift for why this branches on wantsSidebarStyle.
        // Checked before the size class: inside a split-view column the
        // list's own size class is compact, so it took itself for a phone
        // and pushed the open contact into the list column (seen on the
        // unfolded Duo).
        if let detailSelection {
            // Three-column layout (iPad, the unfolded iPhone Duo; see
            // WorkspaceDetailPanes): RootView shows the selected contact
            // in its own column beside this list.
            NavigationStack { listContent }
                .onChange(of: selectedContactDetails?.id, initial: true) { detailSelection.contactDetails = selectedContactDetails }
                .onChange(of: selectedChatContact?.id, initial: true) { detailSelection.contactChat = selectedChatContact }
        } else if PlatformIdiom.wantsSidebarStyle(horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass) {
            // Push navigation fails in this layout (PlatformIdiom.swift),
            // so the contact opens in a sheet.
            NavigationStack {
                listContent
                    .sheet(item: $selectedContactDetails) { contact in
                        ContactDetailView(connection: connection, services: services, contact: contact)
                    }
                    .sheet(item: $selectedChatContact) { contact in
                        ChatDetailView(connection: connection, services: services, thread: .direct(contact: contact, peerHex: contact.publicKeyHex))
                    }
            }
        } else {
            NavigationStack {
                listContent
                    .navigationDestination(item: $selectedContactDetails) { contact in
                        ContactDetailView(connection: connection, services: services, contact: contact)
                    }
                    .navigationDestination(item: $selectedChatContact) { contact in
                        ChatDetailView(connection: connection, services: services, thread: .direct(contact: contact, peerHex: contact.publicKeyHex))
                    }
            }
        }
        #endif
    }

    @ViewBuilder
    private var contactsDetail: some View {
        if let contact = selectedChatContact {
            ChatDetailView(
                connection: connection,
                services: services,
                thread: .direct(contact: contact, peerHex: contact.publicKeyHex)
            )
            .id("chat:\(contact.id)")
        } else if let contact = selectedContactDetails {
            ContactDetailView(connection: connection, services: services, contact: contact)
                .id("contact:\(contact.id)")
        } else {
            ContentUnavailableView(
                "Select a contact",
                systemImage: "person.crop.circle",
                description: Text("Choose a contact to start a chat or manage its mesh settings.")
            )
        }
    }

    private var contactsSearchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search contacts", text: $search)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            if !search.isEmpty {
                Button {
                    search = ""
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

    // Split in two: as one expression, the list and its long modifier
    // chain grew past what the type checker can handle in reasonable time.
    private var listContent: some View {
            listCore
            .alert("Refresh Failed", isPresented: Binding(
                get: { refreshError != nil },
                set: { if !$0 { refreshError = nil } }
            )) {
                Button("OK", role: .cancel) { refreshError = nil }
            } message: {
                Text(refreshError ?? "")
            }
            .sheet(isPresented: $showingImport) {
                ContactImportView(connection: connection, services: services)
            }
            .sheet(isPresented: $showingAddManual) {
                ContactAddManualView(connection: connection, services: services)
            }
            .fileExporter(
                isPresented: Binding(
                    get: { contactListExport != nil },
                    set: { if !$0 { contactListExport = nil } }
                ),
                document: contactListExport,
                contentType: .tabSeparatedText,
                defaultFilename: "SwiftMesh-Contacts-\(connection.displayName.replacingOccurrences(of: "/", with: "-"))"
            ) { result in
                if case .failure(let error) = result {
                    refreshError = "Export failed: \(error.localizedDescription)"
                }
            }
            .sheet(isPresented: $showingStaleContacts, onDismiss: refreshFilteredAndSortedContacts) {
                StaleContactsView(connection: connection)
            }
            .floatingBar(edge: .bottom) {
                if isSelecting {
                    selectionActionBar
                }
            }
            .confirmationDialog(
                "Remove \(selectedContacts.count) contacts from the node?",
                isPresented: $confirmingRemoveSelected,
                titleVisibility: .visible
            ) {
                Button("Remove \(selectedContacts.count)", role: .destructive) {
                    Task { await removeSelected() }
                }
            } message: {
                Text("They come back if they advertise again and auto-add is on.")
            }
            // A filter, sort or search change can hide selected rows; drop
            // them so a bulk action only ever touches what's on screen.
            .onChange(of: filteredRevision) { _, _ in
                guard !selectedContactIDs.isEmpty else { return }
                selectedContactIDs.formIntersection(Set(cachedFilteredAndSorted.map(\.id)))
            }
    }

    private var listCore: some View {
            VStack(spacing: 0) {
            // Pinned above the list, not inside it, so it stays visible
            // while scrolling — an in-list Section (the previous approach)
            // scrolled away with the rest of the content like any other
            // row, despite this same spot's history of claiming to be
            // "always visible." Still a manual field, not .searchable:
            // current iOS renders searchable in the bottom toolbar on
            // iPhone (minimizable to a button), and the macOS pane here has
            // no toolbar context for it at all — both read as "Contacts has
            // no search".
            contactsSearchField
            Divider()
            List {
                Section {
                    Button {
                        showingAddManual = true
                    } label: {
                        Label("Add Contact", systemImage: "person.badge.plus")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button {
                        showingImport = true
                    } label: {
                        Label("Import Contact from QR / URI", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                // Filter and sort only mean something once there are
                // contacts; with none they were clutter around the empty
                // message. Kept when contacts exist but none match, so the
                // filter that hid them can be changed back.
                if !contacts.isEmpty {
                Section {
                    Picker("Filter", selection: $contactTypeFilter) {
                        ForEach(ContactTypeFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)

                    Picker("Sort", selection: $sortOrder) {
                        ForEach(ContactSortOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                    if !groups.isEmpty {
                        groupPicker.pickerStyle(.menu)
                    }
                }
                }
                pendingSection
                // In the list, not overlaid on it: as an overlay it was
                // drawn on top of the rows above.
                if cachedFilteredAndSorted.isEmpty {
                    Section {
                        if contacts.isEmpty {
                            ContentUnavailableView("No contacts", systemImage: "person.crop.circle.badge.questionmark", description: Text("Contacts appear as your node discovers them, or import one."))
                        } else {
                            ContentUnavailableView("No Matching Contacts", systemImage: "line.3.horizontal.decrease.circle", description: Text("Change the filter or search to see more."))
                        }
                    }
                    .listRowBackground(Color.clear)
                }
                if layout == .cards {
                    ForEach(cardRows, id: \.first?.id) { row in
                        HStack(spacing: 10) {
                            ForEach(row) { contact in
                                contactCard(contact)
                            }
                            // Keep a short last row's cards the same width.
                            ForEach(row.count..<cardColumns, id: \.self) { _ in
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                        .listRowSeparator(.hidden)
                    }
                } else {
                ForEach(cachedFilteredAndSorted) { contact in
                    Button {
                        if isSelecting {
                            toggleSelection(contact)
                        } else {
                            open(contact)
                        }
                    } label: {
                        HStack {
                            if isSelecting {
                                Image(systemName: selectedContactIDs.contains(contact.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedContactIDs.contains(contact.id) ? Color.accentColor : .secondary)
                                    .accessibilityHidden(true)
                            }
                            ContactRow(contact: contact)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelecting && selectedContactIDs.contains(contact.id) ? .isSelected : [])
                    .swipeActions(edge: .trailing) {
                        Button("Settings", systemImage: "slider.horizontal.3") {
                            selectedChatContact = nil
                            selectedContactDetails = contact
                        }
                        .tint(.gray)
                        Button(contact.isBlocked ? "Unblock" : "Block", role: .destructive) {
                            contact.isBlocked.toggle()
                            try? modelContext.save()
                            refreshFilteredAndSortedContacts()
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button(contact.pinnedAt != nil ? "Unpin" : "Pin") {
                            contact.pinnedAt = contact.pinnedAt == nil ? .now : nil
                            try? modelContext.save()
                            refreshFilteredAndSortedContacts()
                        }
                        .tint(.orange)
                    }
                    .contextMenu { contactMenu(for: contact, includeSwipeActions: false) }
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
            .onAppear { refreshFilteredAndSortedContacts() }
            .onChange(of: contacts.count) { _, _ in refreshFilteredAndSortedContacts() }
            // The cached row list only knew about count/search/sort/filter
            // changes, so blocking, un-favoriting, or pinning a contact from
            // its detail screen left the list showing the old state until
            // something else happened to trigger a rebuild. Rebuild whenever
            // the detail screen closes (sheet or push) or another opens.
            // Side by side the detail never closes, so also on switching
            // to another contact.
            .onChange(of: selectedContactDetails?.id) { _, _ in
                refreshFilteredAndSortedContacts()
            }
            .onChange(of: search) { _, _ in refreshFilteredAndSortedContacts() }
            .onChange(of: sortOrder) { _, _ in refreshFilteredAndSortedContacts() }
            .onChange(of: contactTypeFilter) { _, _ in refreshFilteredAndSortedContacts() }
            .onChange(of: showBlocked) { _, _ in refreshFilteredAndSortedContacts() }
            .onChange(of: selectedGroupID) { _, _ in refreshFilteredAndSortedContacts() }
            .sheet(isPresented: $showingGroups, onDismiss: refreshFilteredAndSortedContacts) {
                ContactGroupsView(deviceProfileID: connection.profileID)
            }
            .refreshable { await refreshFromDevice() }
            .navigationTitle("Contacts")
            .connectionMenuToolbar()
            #if os(iOS)
            // See ChatsListView's identical fix — this NavigationStack sits
            // below the custom ConnectionStatusBar, so large-title mode
            // stacked a second block of vertical space under it.
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Scan or Paste QR / URI…", systemImage: "qrcode.viewfinder") {
                            showingImport = true
                        }
                        Button("Paste Contact Link", systemImage: "doc.on.clipboard") {
                            Task { await pasteContactLink() }
                        }
                        Button("Enter Public Key…", systemImage: "person.badge.plus") {
                            showingAddManual = true
                        }
                    } label: {
                        Label("Add Contact", systemImage: "plus")
                    }
                }
                // In the narrow list column of the three-column layout the
                // title row had no room for Select as well (the title was
                // cut to "C"), so there it's in the More menu until active.
                ToolbarItem(placement: detailSelection == nil || isSelecting ? .cancellationAction : .secondaryAction) {
                    Button(isSelecting ? "Done" : "Select") {
                        isSelecting.toggle()
                        selectedContactIDs.removeAll()
                    }
                    .disabled(!isSelecting && cachedFilteredAndSorted.isEmpty)
                }
                ToolbarItem(placement: .secondaryAction) {
                    Menu {
                        Picker("Sort", selection: $sortOrder) {
                            ForEach(ContactSortOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        Divider()
                        Picker("Filter", selection: $contactTypeFilter) {
                            ForEach(ContactTypeFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        Toggle("Show Blocked", isOn: $showBlocked)
                        Divider()
                        Picker("Layout", selection: $layoutRaw) {
                            ForEach(ContactsLayout.allCases) { option in
                                Label(option.title, systemImage: option.systemImage).tag(option.rawValue)
                            }
                        }
                        groupPicker
                        Button("Manage Groups…", systemImage: "folder.badge.gearshape") { showingGroups = true }
                        Divider()
                        // Built only when tapped. A ShareLink here would need the
                        // file up front and rewrote it on every list render.
                        Button("Export Contact List…", systemImage: "square.and.arrow.up") {
                            contactListExport = ContactListTSVDocument(text: contactListTSV())
                        }
                        Button(isSyncing ? "Refreshing…" : "Refresh from Device", systemImage: "arrow.clockwise") {
                            Task { await refreshFromDevice() }
                        }
                        .disabled(isSyncing)
                        Button("Find Stale Contacts", systemImage: "clock.badge.questionmark") {
                            showingStaleContacts = true
                        }
                    } label: {
                        Label("Options", systemImage: "ellipsis.circle")
                    }
                }
            }
            }
    }

    private var groupPicker: some View {
        Picker("Group", selection: $selectedGroupID) {
            Text("All Contacts").tag("")
            ForEach(groups) { group in
                Text(group.name).tag(group.id.uuidString)
            }
        }
    }

    /// Wider windows get more cards per row.
    private var cardColumns: Int {
        horizontalSizeClass == .regular ? 4 : 2
    }

    /// Cards are laid out as List rows of `cardColumns`, not a LazyVGrid,
    /// so the List stays lazy (a busy mesh has 1,000+ contacts) and the
    /// add/filter/pending sections above work the same in both layouts.
    private var cardRows: [[PersistedContact]] {
        stride(from: 0, to: cachedFilteredAndSorted.count, by: cardColumns).map {
            Array(cachedFilteredAndSorted[$0..<min($0 + cardColumns, cachedFilteredAndSorted.count)])
        }
    }

    private func contactCard(_ contact: PersistedContact) -> some View {
        let isSelected = isSelecting && selectedContactIDs.contains(contact.id)
        return Button {
            if isSelecting { toggleSelection(contact) } else { open(contact) }
        } label: {
            ContactCard(contact: contact, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu { contactMenu(for: contact, includeSwipeActions: true) }
    }

    /// The long-press menu. Cards have no swipe actions, so they get Pin
    /// and Block here too.
    @ViewBuilder
    private func contactMenu(for contact: PersistedContact, includeSwipeActions: Bool) -> some View {
        Button("Contact Settings", systemImage: "slider.horizontal.3") {
            selectedChatContact = nil
            selectedContactDetails = contact
        }
        // Keep = the firmware's favourite flag, which
        // "Overwrite Oldest When Full" never replaces.
        Button(contact.isFavorite ? "Stop Keeping" : "Keep", systemImage: contact.isFavorite ? "star.slash" : "star") {
            setKept(!contact.isFavorite, for: contact)
        }
        Menu("Groups", systemImage: "folder") {
            ForEach(groups) { group in
                Toggle(group.name, isOn: Binding(
                    get: { group.contains(contact) },
                    set: { group.setMember(contact, $0); try? modelContext.save(); refreshFilteredAndSortedContacts() }
                ))
            }
            Divider()
            Button("Manage Groups…", systemImage: "folder.badge.gearshape") { showingGroups = true }
        }
        if includeSwipeActions {
            Button(contact.pinnedAt != nil ? "Unpin" : "Pin", systemImage: contact.pinnedAt != nil ? "pin.slash" : "pin") {
                contact.pinnedAt = contact.pinnedAt == nil ? .now : nil
                try? modelContext.save()
                refreshFilteredAndSortedContacts()
            }
            Button(contact.isBlocked ? "Unblock" : "Block", systemImage: "hand.raised", role: .destructive) {
                contact.isBlocked.toggle()
                try? modelContext.save()
                refreshFilteredAndSortedContacts()
            }
        }
    }

    private var selectedContacts: [PersistedContact] {
        cachedFilteredAndSorted.filter { selectedContactIDs.contains($0.id) }
    }

    private var selectionActionBar: some View {
        HStack {
            Button(selectedContactIDs.count == cachedFilteredAndSorted.count ? "Deselect All" : "Select All") {
                if selectedContactIDs.count == cachedFilteredAndSorted.count {
                    selectedContactIDs.removeAll()
                } else {
                    selectedContactIDs = Set(cachedFilteredAndSorted.map(\.id))
                }
            }
            Spacer()
            Menu {
                Button("Keep", systemImage: "star") { Task { await setKeptForSelected(true) } }
                Button("Stop Keeping", systemImage: "star.slash") { Task { await setKeptForSelected(false) } }
                Button("Block", systemImage: "hand.raised") { setBlockedForSelected(true) }
                Button("Unblock", systemImage: "hand.raised.slash") { setBlockedForSelected(false) }
                Divider()
                Button("Remove from Node", systemImage: "trash", role: .destructive) {
                    confirmingRemoveSelected = true
                }
            } label: {
                Label("\(selectedContactIDs.count) Selected", systemImage: "ellipsis.circle")
            }
            .disabled(selectedContactIDs.isEmpty || isApplyingBulkAction)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    private func toggleSelection(_ contact: PersistedContact) {
        if selectedContactIDs.contains(contact.id) {
            selectedContactIDs.remove(contact.id)
        } else {
            selectedContactIDs.insert(contact.id)
        }
    }

    private func setKeptForSelected(_ kept: Bool) async {
        isApplyingBulkAction = true
        defer { isApplyingBulkAction = false }
        let targets = selectedContacts
        for contact in targets where contact.isFavorite != kept {
            if let error = await ContactActions.setKept(kept, for: contact, session: connection.currentSession, modelContext: modelContext) {
                ActionToastCenter.shared.show(error)
                break
            }
        }
        refreshFilteredAndSortedContacts()
    }

    private func setBlockedForSelected(_ blocked: Bool) {
        for contact in selectedContacts {
            contact.isBlocked = blocked
        }
        try? modelContext.save()
        refreshFilteredAndSortedContacts()
    }

    private func removeSelected() async {
        isApplyingBulkAction = true
        defer { isApplyingBulkAction = false }
        let targets = selectedContacts
        var removed = 0
        for contact in targets {
            if let error = await ContactActions.remove(contact, session: connection.currentSession, modelContext: modelContext) {
                ActionToastCenter.shared.show("Removed \(removed) of \(targets.count). \(error)")
                break
            }
            removed += 1
        }
        if removed == targets.count {
            ActionToastCenter.shared.show("Removed \(removed) contacts")
        }
        selectedContactIDs.removeAll()
        refreshFilteredAndSortedContacts()
    }

    private func setKept(_ kept: Bool, for contact: PersistedContact) {
        Task {
            if let error = await ContactActions.setKept(kept, for: contact, session: connection.currentSession, modelContext: modelContext) {
                ActionToastCenter.shared.show(error)
            } else {
                ActionToastCenter.shared.show(kept ? "Kept \(contact.advertisedName)" : "Stopped keeping \(contact.advertisedName)")
            }
            refreshFilteredAndSortedContacts()
        }
    }

    /// Adds the contact whose meshcore:// link is on the clipboard, in either
    /// format ContactLink understands.
    private func pasteContactLink() async {
        #if os(iOS)
        let clipboard = UIPasteboard.general.string
        #else
        let clipboard = NSPasteboard.general.string(forType: .string)
        #endif
        guard let clipboard, let link = ContactLink.parse(clipboard) else {
            ActionToastCenter.shared.show("The clipboard doesn't contain a contact link")
            return
        }
        guard let session = connection.currentSession else {
            ActionToastCenter.shared.show("Not connected")
            return
        }
        do {
            try await link.add(to: session)
            await services.contacts.refreshAfterAdding(session: session, deviceProfileID: connection.profileID, publicKey: link.publicKey)
            ActionToastCenter.shared.show("Contact added")
        } catch {
            ActionToastCenter.shared.show("Couldn't add the contact: \(error.userMessage)")
        }
    }

    /// Split out of `body`, which grew past what the type checker can
    /// handle in reasonable time.
    @ViewBuilder
    private var pendingSection: some View {
        if !services.pendingContacts.pending.isEmpty {
            Section {
                ForEach(services.pendingContacts.pending, id: \.id) { contact in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(contact.advertisedName)
                            Text(pendingDetail(for: contact))
                                .font(.caption).foregroundStyle(.secondary)
                            if let reason = pendingReason(for: contact) {
                                Text(reason)
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        Button("Approve") { Task { await services.pendingContacts.approve(contact) } }
                            .buttonStyle(.borderedProminent)
                        Button("Dismiss", role: .destructive) { services.pendingContacts.dismiss(contact) }
                            .buttonStyle(.bordered)
                    }
                }
            } header: {
                HStack {
                    Text("Pending Approval")
                    Spacer()
                    // Changing Contact Discovery (Device tab) only
                    // affects *future*
                    // advertisements from landing here — it does
                    // nothing to whatever already accumulated
                    // before the change. Per-row Approve/Dismiss
                    // existed; clearing or accepting a whole backlog
                    // one row at a time had no bulk option even
                    // though the service itself supported dismissAll.
                    // Approve All is the same idea for the opposite
                    // direction — no reason to offer only one.
                    Button("Approve All") { services.pendingContacts.approveAll() }
                        .font(.caption)
                    Button("Dismiss All") { services.pendingContacts.dismissAll() }
                        .font(.caption)
                }
            } footer: {
                // Approve failures (the device rejecting or timing out
                // on the add) were stored in `lastError` but never
                // shown, so a failed Approve All looked like a dead button.
                VStack(alignment: .leading, spacing: 6) {
                    if let error = services.pendingContacts.lastError {
                        Text("Couldn't approve: \(error)")
                            .foregroundStyle(.red)
                    }
                    if autoAddConfig != nil {
                        Text("The node didn't add these on its own. Each one says why, where the app can tell.")
                        Button("Change in Device › Node › Contact Discovery") {
                            WorkspaceNavigation.show(.device)
                        }
                        .font(.caption)
                    }
                }
            }
            .task(id: services.pendingContacts.pending.count) {
                autoAddConfig = await services.nodeConfig.getAutoAdd()
            }
        }
    }

    /// Why the node didn't add this one on its own — mirrors the firmware's
    /// auto-add checks. The node-type switches only count when the node is
    /// set to add selected types only (manual add on); otherwise every type
    /// is added. Then it must be within Max Hops, and there must be room.
    /// The firmware's pending push carries no route, so the hop count comes
    /// from the advert itself as heard in the RX log (HeardNodeDirectory).
    private func pendingReason(for contact: MeshContact) -> String? {
        guard let config = autoAddConfig else { return nil }
        if connection.selfInfo?.manualAddContacts == true {
            let (bit, kind): (UInt8, String) = switch contact.typeRawValue {
            case ContactType.chat.rawValue: (AutoAddConfig.contactsBit, String(localized: "Chat contacts"))
            case ContactType.repeater.rawValue: (AutoAddConfig.repeatersBit, String(localized: "Repeaters"))
            case ContactType.room.rawValue: (AutoAddConfig.roomServersBit, String(localized: "Room servers"))
            case 4: (AutoAddConfig.sensorsBit, String(localized: "Sensors"))
            default: (0, "")
            }
            if bit == 0 || config.bitmask & bit == 0 {
                return bit == 0 ? nil : String(localized: "\(kind) aren't set to be added automatically")
            }
        }
        if config.maxHops > 0, let hops = pendingHops(for: contact), hops >= Int(config.maxHops) {
            return String(localized: "Heard \(hops) hops away — beyond the Max Hops limit (\(config.maxHops))")
        }
        if let maxContacts = connection.deviceInfo?.maxContacts, maxContacts > 0, contacts.count >= maxContacts {
            if config.bitmask & AutoAddConfig.overwriteOldestBit == 0 {
                return String(localized: "The node's contact list is full")
            }
            // Overwrite Oldest only replaces non-favourites.
            if !contacts.contains(where: { !$0.isFavorite }) {
                return String(localized: "The node's contact list is full of favourites, which Overwrite Oldest won't replace")
            }
        }
        return String(localized: "The node didn't add this one, and none of its auto-add settings explain why")
    }

    /// How far away the node was heard: the contact's own route if it has
    /// one, else the shortest path its latest advert arrived by.
    private func pendingHops(for contact: MeshContact) -> Int? {
        if !contact.isFloodPath { return contact.pathHopCount }
        return HeardNodeDirectory.shared.entry(forKeyHex: contact.publicKey.hexString)?.hopCount
    }

    /// "Repeater · 3 hops · a1b2c3d4" under a pending contact's name, in
    /// place of the bare public key.
    private func pendingDetail(for contact: MeshContact) -> String {
        let kind = switch contact.typeRawValue {
        case ContactType.repeater.rawValue: String(localized: "Repeater")
        case ContactType.room.rawValue: String(localized: "Room server")
        case 4: String(localized: "Sensor")
        default: String(localized: "Companion")
        }
        var parts = [kind]
        if let hops = pendingHops(for: contact) {
            parts.append(hops == 0 ? String(localized: "direct") : String(localized: "\(hops) hops"))
        }
        parts.append(String(contact.publicKey.hexString.prefix(8)))
        return parts.joined(separator: " · ")
    }

    private func refreshFromDevice() async {
        guard let session = connection.currentSession else {
            refreshError = "Not connected."
            return
        }
        isSyncing = true
        ActionToastCenter.shared.show("Refreshing contacts…")
        let ok = await services.contacts.refresh(session: session, deviceProfileID: connection.profileID)
        refreshError = ok ? nil : "Refresh failed — check the connection and try again."
        isSyncing = false
        if ok { ActionToastCenter.shared.show("Contacts refreshed") }
    }

    private func open(_ contact: PersistedContact) {
        if contact.typeRawValue == ContactType.chat.rawValue {
            selectedChatContact = contact
        } else {
            selectedChatContact = nil
            selectedContactDetails = contact
        }
    }

    private func contactListTSV() -> String {
        // Tabs/newlines in names would break the columns.
        func clean(_ value: String) -> String {
            value.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
        }
        let lines = contacts.map { "\(clean($0.advertisedName))\t\($0.publicKeyHex)\t\($0.typeRawValue)" }
        return (["Name\tPublicKey\tType"] + lines).joined(separator: "\n")
    }
}

/// Plain TSV export of the contact list (names, keys, types). This is a
/// readable list, not a restorable backup; full backups live in Settings.
struct ContactListTSVDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.tabSeparatedText] }
    let text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/// A contact's type as a short coloured tag, in its type colour.
private struct ContactTypeTag: View {
    let contact: PersistedContact

    var body: some View {
        Text(label)
            .font(.caption2.weight(.bold))
            .textCase(.uppercase)
            .foregroundStyle(contactTypeColor(contact))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(contactTypeColor(contact).opacity(0.15), in: Capsule())
            // Never broken over lines ("RE-PEAT-ER" in the narrow list
            // column of the three-column layout); the text beside it gives
            // way instead.
            .lineLimit(1)
            .fixedSize()
    }

    private var label: LocalizedStringKey {
        switch contact.typeRawValue {
        case ContactType.repeater.rawValue: "Repeater"
        case ContactType.room.rawValue: "Room"
        case 4: "Sensor"
        default: "Companion"
        }
    }
}

/// The type colour from Settings (or the contact's own colour, if set).
private func contactTypeColor(_ contact: PersistedContact) -> Color {
    if let hex = contact.avatarColorHex, let color = Color(hexRGB: hex) { return color }
    return NodeTypeColors.color(for: ContactType(rawValue: contact.typeRawValue) ?? .chat)
}

private func hopSummary(_ contact: PersistedContact) -> LocalizedStringKey {
    contact.isFloodPath ? "Flood routing" : "\(decodePathLen(contact.outPathLength)?.hopCount ?? 0) hop(s)"
}

struct ContactRow: View {
    let contact: PersistedContact

    var body: some View {
        HStack(spacing: 12) {
            // A band of the type colour down the leading edge.
            Capsule()
                .fill(contactTypeColor(contact))
                .frame(width: 4, height: 40)
            NodeAvatar(contact: contact, size: 46)
                .shadow(color: contactTypeColor(contact).opacity(0.35), radius: 4, y: 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(contact.advertisedName)
                    .font(.body.weight(.semibold))
                    .strikethrough(contact.isBlocked)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    ContactTypeTag(contact: contact)
                    Text(hopSummary(contact))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            Spacer()
            if contact.isFavorite {
                Image(systemName: "star.fill")
                    .foregroundStyle(.yellow)
                    .font(.subheadline)
                    .accessibilityLabel("Favorite")
            }
            HealthScoreBadge(contact: contact)
        }
        .padding(.vertical, 3)
    }
}

struct ContactCard: View {
    let contact: PersistedContact
    let isSelected: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let tint = contactTypeColor(contact)
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                NodeAvatar(contact: contact, size: 64)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 3))
                    .shadow(color: tint.opacity(0.45), radius: 6, y: 3)
                if contact.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                        .shadow(radius: 1)
                        .accessibilityLabel("Favorite")
                }
            }
            .padding(.top, 14)
            Text(contact.advertisedName)
                .font(.subheadline.weight(.semibold))
                .strikethrough(contact.isBlocked)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            ContactTypeTag(contact: contact)
            HStack(spacing: 6) {
                Text(hopSummary(contact))
                    .font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(1)
                HealthScoreBadge(contact: contact)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 170)
        .padding(.horizontal, 8).padding(.bottom, 10)
        .background {
            shape.fill(.background.secondary)
            // The type-colour band across the top, behind the avatar.
            VStack(spacing: 0) {
                LinearGradient(colors: [tint, tint.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .frame(height: 46)
                Spacer(minLength: 0)
            }
            .clipShape(shape)
        }
        .overlay {
            shape.strokeBorder(isSelected ? Color.accentColor : tint.opacity(0.3), lineWidth: isSelected ? 3 : 1)
        }
        .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
        .contentShape(shape)
    }
}
