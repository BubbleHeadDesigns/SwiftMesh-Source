//
//  MeshAnalyzerChatView.swift
//  SwiftMesh
//
//  A real back-and-forth conversation about retained mesh diagnostics —
//  distinct from Settings > Mesh Analysis's "Analyze Mesh Health" button
//  (a single canned report) and from Siri's "Ask About Mesh" (answers one
//  question at a time, with no memory between separate Siri invocations).
//  This view drives MeshLogAnalysisService.converse(_:), which keeps the
//  same on-device LanguageModelSession across every message in the chat,
//  so a follow-up question genuinely has the prior exchange as context.
//

import SwiftUI

private struct ChatMessage: Identifiable {
    let id = UUID()
    let text: String
    let isFromUser: Bool
}

struct MeshAnalyzerChatView: View {
    @State private var messages: [ChatMessage] = []
    @State private var draft = ""
    @State private var isWaitingForReply = false
    @FocusState private var composerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if messages.isEmpty {
                ContentUnavailableView(
                    "Ask About Your Mesh",
                    systemImage: "bubble.left.and.bubble.right",
                    description: Text("Ask questions about your retained diagnostics logs — connection history, errors, signal quality, known contacts. Follow-up questions keep the context of this conversation.")
                )
                .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(messages) { message in
                                bubble(message)
                            }
                            if isWaitingForReply {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Thinking…").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding()
                    }
                    .onChange(of: messages.count) { _, _ in
                        if let last = messages.last {
                            withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                }
            }

            Divider()

            HStack(spacing: 8) {
                TextField("Ask about your mesh…", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .focused($composerFocused)
                    .onSubmit(send)
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWaitingForReply)
            }
            .padding(12)
        }
        .navigationTitle("Mesh Analyzer")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Conversation", systemImage: "arrow.clockwise") {
                    Task { await MeshLogAnalysisService.shared.resetConversation() }
                    messages.removeAll()
                }
                .disabled(messages.isEmpty)
            }
        }
    }

    private func bubble(_ message: ChatMessage) -> some View {
        HStack {
            if message.isFromUser { Spacer(minLength: 40) }
            Text(message.text)
                .font(.subheadline)
                .padding(10)
                .background(message.isFromUser ? Color.accentColor : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
                .foregroundStyle(message.isFromUser ? .white : .primary)
            if !message.isFromUser { Spacer(minLength: 40) }
        }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        messages.append(ChatMessage(text: text, isFromUser: true))
        isWaitingForReply = true
        Task {
            let reply = await MeshLogAnalysisService.shared.converse(text)
            messages.append(ChatMessage(text: reply, isFromUser: false))
            isWaitingForReply = false
        }
    }
}
