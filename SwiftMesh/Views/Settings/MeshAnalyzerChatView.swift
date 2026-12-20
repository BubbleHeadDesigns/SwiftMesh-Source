import SwiftUI

private struct AnalyzerTurn: Identifiable {
    let id = UUID()
    let question: String
    let topic: MeshAnalyzerConversation.Topic?
    var reply: MeshAnalyzerConversation.Reply?
}

struct MeshAnalyzerChatView: View {
    @AppStorage(MeshLogStorage.siriAnalysisEnabledKey) private var enabled = false
    @State private var conversation = MeshAnalyzerConversation()
    @State private var turns: [AnalyzerTurn] = []
    @State private var draft = ""
    @State private var showingEvidence = false
    @FocusState private var composerFocused: Bool

    private var pending: AnalyzerTurn? {
        guard let last = turns.last, last.reply == nil else { return nil }
        return last
    }

    var body: some View {
        VStack(spacing: 0) {
            if enabled {
                transcript
                Divider()
                composer
            } else {
                ContentUnavailableView("Mesh analysis is off", systemImage: "sparkles",
                    description: Text("Enable Siri and on-device analysis in Settings to use Mesh Analyzer."))
            }
        }
        .navigationTitle("Mesh Analyzer")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Conversation", systemImage: "arrow.clockwise", action: reset)
                    .disabled(turns.isEmpty && draft.isEmpty)
            }
        }
        .task(id: pending?.id) {
            guard let turn = pending else { return }
            let reply = await conversation.reply(to: turn.question, topic: turn.topic)
            guard !Task.isCancelled, turns.last?.id == turn.id else { return }
            guard enabled, let reply else { reset(); return }
            turns[turns.count - 1].reply = reply
        }
        .onChange(of: enabled) { if !enabled { reset() } }
        .onDisappear(perform: reset)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if turns.isEmpty {
                        Text("Check your mesh").font(.title2.bold())
                        Text("Choose a topic or ask a question. SwiftMesh uses local diagnostic counts and signal readings. Apple Intelligence can explain them on this device.")
                        Text("Without an AI answer, you’ll see the recorded figures.").foregroundStyle(.secondary)
                    } else if let evidence = turns.first?.reply?.evidence {
                        DisclosureGroup(isExpanded: $showingEvidence) {
                            Text(evidence.text).font(.callout).textSelection(.enabled)
                            Text("Start a new conversation to refresh. Contacts may appear on multiple radios.")
                                .font(.caption).foregroundStyle(.secondary)
                        } label: {
                            Text("Evidence · \(evidence.capturedAt.formatted(date: .abbreviated, time: .shortened))")
                        }
                    }
                    ForEach(turns) { turn in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(turn.question).font(.headline)
                            if let reply = turn.reply {
                                Text(reply.usedModel ? "Apple Intelligence · Check against evidence" : "Local statistics")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(reply.text).textSelection(.enabled)
                            } else {
                                ProgressView("Checking local diagnostics…")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
                    }
                    ForEach(MeshAnalyzerConversation.Topic.allCases, id: \.rawValue) { topic in
                        Button(LocalizedStringKey(topic.rawValue)) { ask(topic.question, topic: topic) }
                            .buttonStyle(.bordered)
                            .disabled(pending != nil)
                    }
                }.padding()
            }
            .onChange(of: turns.count) {
                if let last = turns.last { proxy.scrollTo(last.id, anchor: .top) }
            }
        }
    }

    private var composer: some View {
        HStack(spacing: 8) {
            TextField("Ask about your mesh…", text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .focused($composerFocused)
                .onSubmit { ask(draft) }
            Button("Ask", systemImage: "arrow.up.circle.fill") { ask(draft) }
                .labelStyle(.iconOnly).font(.title2)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pending != nil)
        }.padding(12)
    }

    private func ask(_ question: String, topic: MeshAnalyzerConversation.Topic? = nil) {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled, pending == nil, !text.isEmpty else { return }
        if topic == nil { draft = "" }
        composerFocused = false
        turns.append(AnalyzerTurn(question: text, topic: topic))
    }

    private func reset() {
        conversation = MeshAnalyzerConversation()
        turns.removeAll()
        draft = ""
        showingEvidence = false
    }
}
