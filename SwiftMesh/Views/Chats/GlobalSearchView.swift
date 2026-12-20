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

    /// Capped so a very long mesh history can't make every keystroke scan
    /// and render an unbounded result list.
    private static let maxResults = 200

    init(connection: DeviceConnection, services: DeviceServices) {
        self.connection = connection
        self.services = services
        let profileID = connection.profileID
        _contacts = Query(filter: #Predicate<PersistedContact> { $0.deviceProfileID == profileID })
        _channels = Query(filter: #Predicate<PersistedChannel> { $0.deviceProfileID == profileID })
    }

    private func runSearch(_ query: String) {
        guard !query.isEmpty else {
            matches = []
            settledQuery = ""
            return
        }
        let profileID = connection.profileID
        var descriptor = FetchDescriptor<PersistedMessage>(
            predicate: #Predicate {
                $0.deviceProfileID == profileID && $0.isDeletedLocally == false && $0.text.localizedStandardContains(query)
            },
            sortBy: [SortDescriptor(\.receivedAt, order: .reverse)]
        )
        descriptor.fetchLimit = Self.maxResults
        matches = (try? modelContext.fetch(descriptor)) ?? []
        settledQuery = query
    }

    var body: some View {
        NavigationStack {
            List {
                if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("Search All Messages", systemImage: "magnifyingglass", description: Text("Find a message across every direct message, channel, and room."))
                } else {
                    if matches.isEmpty {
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
                        if matches.count >= Self.maxResults {
                            Text("Showing the most recent \(Self.maxResults) matches. Narrow your search to see older ones.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
