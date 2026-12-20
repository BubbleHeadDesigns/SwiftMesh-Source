//
//  GlobalSearchView.swift
//  SwiftMesh
//
//  Search across every direct/channel/room conversation at once, unlike
//  ChatsListView's own search field (which only matches thread titles and
//  which threads *contain* a match, not the matching messages themselves).
//  Results are individual messages; tapping one opens its actual
//  conversation via the same ChatDetailView every other entry point uses.
//

import SwiftUI
import SwiftData

/// Use the last row's sort keys so newly arriving messages cannot shift
/// subsequent pages. A backup may restore many rows with the same timestamp.
enum MessageHistorySearch {
    struct Cursor {
        let receivedAt: Date
        let id: UUID
    }

    struct Page {
        let rows: [PersistedMessage]
        let next: Cursor?
    }

    static let pageSize = 100

    @MainActor
    static func page(profileID: String, query: String, after cursor: Cursor? = nil,
                     in context: ModelContext) throws -> Page {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return Page(rows: [], next: nil) }
        let predicate: Predicate<PersistedMessage>
        if let cursor {
            let date = cursor.receivedAt
            let id = cursor.id
            predicate = #Predicate {
                $0.deviceProfileID == profileID && !$0.isDeletedLocally && !$0.isKeywordFiltered &&
                ($0.receivedAt < date || ($0.receivedAt == date && $0.id > id)) &&
                $0.text.localizedStandardContains(term)
            }
        } else {
            predicate = #Predicate {
                $0.deviceProfileID == profileID && !$0.isDeletedLocally && !$0.isKeywordFiltered &&
                $0.text.localizedStandardContains(term)
            }
        }
        var request = FetchDescriptor<PersistedMessage>(predicate: predicate,
            sortBy: [SortDescriptor(\.receivedAt, order: .reverse), SortDescriptor(\.id)])
        request.fetchLimit = pageSize + 1
        let result = try context.fetch(request)
        let rows = Array(result.prefix(pageSize))
        let next = result.count > pageSize ? rows.last.map { Cursor(receivedAt: $0.receivedAt, id: $0.id) } : nil
        return Page(rows: rows, next: next)
    }
}

struct GlobalSearchView: View {
    let connection: DeviceConnection
    let services: DeviceServices
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @Query private var contacts: [PersistedContact]
    @Query private var channels: [PersistedChannel]

    @State private var searchText = ""
    @State private var selectedMessage: PersistedMessage?
    /// Matches for the last settled query. Fetched with a store-side
    /// predicate and fetchLimit after a short debounce, so typing doesn't
    /// load the whole message history or rescan it per keystroke.
    @State private var matches: [PersistedMessage] = []
    @State private var settledQuery = ""

    @State private var nextPage: MessageHistorySearch.Cursor?
    @State private var searchFailed = false

    init(connection: DeviceConnection, services: DeviceServices) {
        self.connection = connection
        self.services = services
        let profileID = connection.profileID
        _contacts = Query(filter: #Predicate<PersistedContact> { $0.deviceProfileID == profileID })
        _channels = Query(filter: #Predicate<PersistedChannel> { $0.deviceProfileID == profileID })
    }

    private func runSearch(_ query: String, after cursor: MessageHistorySearch.Cursor? = nil) {
        do {
            let page = try MessageHistorySearch.page(profileID: connection.profileID, query: query,
                                                      after: cursor, in: modelContext)
            if cursor == nil { matches = page.rows } else { matches.append(contentsOf: page.rows) }
            nextPage = page.next
            searchFailed = false
        } catch {
            searchFailed = true
        }
        settledQuery = query
    }

    var body: some View {
        NavigationStack {
            List {
                if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("Search All Messages", systemImage: "magnifyingglass", description: Text("Find a message across every direct message, channel, and room."))
                } else {
                    if matches.isEmpty && !searchFailed {
                        if settledQuery == searchText.trimmingCharacters(in: .whitespacesAndNewlines) {
                            ContentUnavailableView.search(text: searchText)
                        }
                    } else {
                        ForEach(matches) { message in
                            Button {
                                selectedMessage = message
                            } label: {
                                resultRow(for: message)
                            }
                            .buttonStyle(.plain)
                        }
                        if searchFailed {
                            Button("Retry") { runSearch(settledQuery, after: nextPage) }
                        } else if let nextPage {
                            Button("More", systemImage: "chevron.down") {
                                runSearch(settledQuery, after: nextPage)
                            }
                        }
                    }
                }
            }
            // .searchable is safe here: this view owns the sheet's root
            // NavigationStack. ChatDetailView avoids it because it can be
            // nested inside another sheet's stack.
            .searchable(text: $searchText, prompt: "Search all conversations")
            .task(id: searchText) {
                let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                if query == settledQuery { return }
                matches = []
                nextPage = nil
                searchFailed = false
                settledQuery = ""
                if !query.isEmpty {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                }
                runSearch(query)
            }
            .navigationTitle("Search")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(item: $selectedMessage) { message in
                if let thread = thread(for: message) {
                    ChatDetailView(connection: connection, services: services, thread: thread, scrollToMessageID: message.id)
                } else {
                    ContentUnavailableView("Conversation unavailable", systemImage: "bubble.left.and.bubble.right")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }

    @ViewBuilder
    private func resultRow(for message: PersistedMessage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(threadLabel(for: message))
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(message.receivedAt, style: .date)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(message.imageData != nil ? "📷 Photo" : message.text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.vertical, 2)
    }

    /// Best-effort display name for the conversation a message belongs to
    /// — mirrors ChatsListView.summaries' own fallbacks (contact/channel
    /// name when known, otherwise a short hex prefix).
    private func threadLabel(for message: PersistedMessage) -> String {
        switch MessageKind(rawValue: message.kindRawValue) {
        case .direct:
            guard let peerHex = message.peerPublicKeyHex else { return "Unknown" }
            return contacts.first { $0.publicKeyHex == peerHex }?.advertisedName ?? String(peerHex.prefix(8))
        case .room:
            guard let peerHex = message.peerPublicKeyHex else { return "Room" }
            return contacts.first { $0.publicKeyHex == peerHex }?.advertisedName ?? "Room"
        case .channel:
            guard let index = message.channelIndex else { return "Channel" }
            return channels.first { $0.index == index }?.name ?? "Channel \(index)"
        case nil:
            return "Unknown"
        }
    }

    private func thread(for message: PersistedMessage) -> ChatThread? {
        switch MessageKind(rawValue: message.kindRawValue) {
        case .direct:
            guard let peerHex = message.peerPublicKeyHex else { return nil }
            return .direct(contact: contacts.first { $0.publicKeyHex == peerHex }, peerHex: peerHex)
        case .room:
            guard let peerHex = message.peerPublicKeyHex,
                  let contact = contacts.first(where: { $0.publicKeyHex == peerHex })
            else { return nil }
            return .room(contact: contact, roomHex: peerHex)
        case .channel:
            guard let index = message.channelIndex,
                  let channel = channels.first(where: { $0.index == index })
            else { return nil }
            return .channel(channel)
        case nil:
            return nil
        }
    }
}
