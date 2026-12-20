//
//  ChatListView.swift
//  SwiftMeshWatch
//

import SwiftUI

struct ChatListView: View {
    @Environment(WatchConnectivityClient.self) private var client

    var body: some View {
        NavigationStack {
            Group {
                if client.chats.isEmpty {
                    ContentUnavailableView(
                        "No Chats",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text(client.isPhoneReachable
                            ? "Open SwiftMesh on your iPhone and connect a node."
                            : "Bring your iPhone nearby to sync chats.")
                    )
                } else {
                    List(client.chats) { chat in
                        NavigationLink(value: chat) {
                            ChatRow(chat: chat)
                        }
                    }
                }
            }
            .navigationTitle("SwiftMesh")
            .navigationDestination(for: WatchChatSummary.self) { chat in
                ChatThreadView(chat: chat)
            }
        }
    }
}

private struct ChatRow: View {
    let chat: WatchChatSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if chat.isMuted {
                    Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.secondary)
                        .accessibilityLabel("Muted")
                } else if chat.isMentionsOnly {
                    Image(systemName: "at").font(.caption2).foregroundStyle(.secondary)
                        .accessibilityLabel("Mentions only")
                }
                Text(chat.title).font(.headline).lineLimit(1)
                Spacer()
                if chat.unreadCount > 0 {
                    Text("\(chat.unreadCount)")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(chat.hasQuietBadge ? Color.gray : Color.accentColor, in: Capsule())
                        .foregroundStyle(.white)
                        .accessibilityLabel("\(chat.unreadCount) unread")
                }
            }
            if let preview = chat.lastMessagePreview {
                Text(preview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}
