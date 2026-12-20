//
//  ChatThreadView.swift
//  SwiftMeshWatch
//

import SwiftUI

struct ChatThreadView: View {
    let chat: WatchChatSummary
    @Environment(WatchConnectivityClient.self) private var client
    @Environment(WatchLocation.self) private var location
    @State private var isLocating = false
    @State private var confirmingShareLocation = false
    @AppStorage(WatchSettings.sendLocationWithMessagesKey) private var sendLocationWithMessages = false
    @State private var locationFailed = false
    @State private var messages: [WatchMessage] = []
    @State private var draft = ""
    @State private var isSending = false
    @State private var isLoading = true
    @State private var sendFailed = false
    @State private var isOffline = false
    /// Messages queued while the phone was away, shown until the phone
    /// reports them as its own.
    @State private var queued: [WatchMessage] = []

    /// How often the open thread re-fetches while the phone is reachable,
    /// so new messages and delivery changes show up without leaving it.
    private static let refreshInterval: Duration = .seconds(4)

    private var quickReplies: [String] {
        let lastIncoming = messages.last(where: { !$0.isOutgoing })?.text
        return WatchQuickReplies.suggestions(lastIncoming: lastIncoming, canned: client.cannedMessages)
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if messages.isEmpty {
                    Text("No recent messages").font(.caption).foregroundStyle(.secondary)
                }
                if isOffline {
                    Label("iPhone not reachable. Showing saved messages.", systemImage: "iphone.slash")
                        .font(.caption2).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
                ForEach(messages + queued) { message in
                    MessageRow(message: message, showsSender: chat.isChannel == true) {
                        Task { await retry(message) }
                    }
                    .id(message.id)
                    .listRowBackground(Color.clear)
                }
                composer
                Color.clear
                    .frame(height: 1)
                    .id("composer")
                    .listRowBackground(Color.clear)
            }
            .onChange(of: messages.last?.id) { _, _ in
                proxy.scrollTo("composer", anchor: .bottom)
            }
        }
        .navigationTitle(chat.title)
        .task { await refreshLoop() }
        .onAppear { client.markRead(threadKey: chat.threadKey) }
    }

    /// Each control is its own list row. They used to share one row, and a
    /// List fires every button in a row on a tap anywhere in it: tapping the
    /// text field or Send also ran Share My Location, so every message from
    /// the watch was followed by the wearer's exact position, and the text
    /// field's input sheet (with dictation) never got the tap.
    @ViewBuilder
    private var composer: some View {
        if !quickReplies.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(quickReplies, id: \.self) { reply in
                        Button(reply) { send(reply) }
                            .font(.caption)
                            .buttonStyle(.bordered)
                            .disabled(isSending)
                    }
                }
            }
            .listRowBackground(Color.clear)
        }
        // Tapping the field opens the system input sheet: dictation,
        // Scribble or the keyboard, whichever the watch offers.
        TextField("Message", text: $draft)
            .onSubmit { send(draft) }
            .submitLabel(.send)
        if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Button {
                send(draft)
            } label: {
                Label(isSending ? "Sending…" : "Send", systemImage: isSending ? "hourglass" : "arrow.up.circle.fill")
            }
            .disabled(isSending)
        }
        if sendFailed {
            Text("Not sent. Check that your iPhone is nearby and connected.")
                .font(.caption2).foregroundStyle(.red)
                .listRowBackground(Color.clear)
        }
        Button {
            confirmingShareLocation = true
        } label: {
            Label(isLocating ? "Finding location…" : "Share My Location", systemImage: "location.fill")
                .font(.caption)
        }
        .disabled(isSending || isLocating)
        // Your exact position, and on a channel everyone on it can read it:
        // never on a single tap.
        .confirmationDialog(
            chat.isChannel == true ? "Send your exact location to everyone on \(chat.title)?" : "Send your exact location to \(chat.title)?",
            isPresented: $confirmingShareLocation,
            titleVisibility: .visible
        ) {
            Button("Share Location") { Task { await shareLocation() } }
            Button("Cancel", role: .cancel) {}
        }
        if locationFailed {
            Text(location.isDenied ? "Location is off for SwiftMesh. Turn it on in the Watch's Settings." : "Couldn't get a location fix. Try again outside.")
                .font(.caption2).foregroundStyle(.red)
                .listRowBackground(Color.clear)
        }
    }

    private func refreshLoop() async {
        await load()
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.refreshInterval)
            guard !Task.isCancelled, client.isPhoneReachable else { continue }
            await load()
        }
    }

    private func load() async {
        let result = await client.fetchMessages(threadKey: chat.threadKey)
        isOffline = !result.isLive
        if result.isLive || messages.isEmpty { messages = result.messages }
        if result.isLive {
            // The phone has them now (sent, or failed and shown as such).
            queued.removeAll { pending in messages.contains { $0.isOutgoing && $0.text == pending.text } }
        }
        isLoading = false
        if result.isLive, result.messages.contains(where: { !$0.isOutgoing }) { client.markRead(threadKey: chat.threadKey) }
    }

    /// `followWithLocation` is false for the location message itself, so it
    /// never triggers another one.
    private func send(_ raw: String, followWithLocation: Bool = true) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return }
        isSending = true
        sendFailed = false
        Task {
            var accepted = false
            switch await client.send(text: text, threadKey: chat.threadKey) {
            case .sent:
                if text == draft.trimmingCharacters(in: .whitespacesAndNewlines) { draft = "" }
                accepted = true
                await load()
            case .queued:
                if text == draft.trimmingCharacters(in: .whitespacesAndNewlines) { draft = "" }
                accepted = true
                queued.append(WatchMessage(id: "queued-\(UUID().uuidString)", text: text, isOutgoing: true, timestamp: .now, delivery: .queued))
            case .failed:
                sendFailed = true
            }
            isSending = false
            // Opt-in (Status > Settings, off by default).
            if accepted, followWithLocation, sendLocationWithMessages {
                await shareLocation()
            }
        }
    }

    private func shareLocation() async {
        isLocating = true
        locationFailed = false
        let fix = await location.currentFix()
        isLocating = false
        guard let fix else {
            locationFailed = true
            return
        }
        send(WatchCompass.locationMessage(latitude: fix.latitude, longitude: fix.longitude), followWithLocation: false)
    }

    private func retry(_ message: WatchMessage) async {
        guard await client.retry(messageID: message.id) else {
            sendFailed = true
            return
        }
        sendFailed = false
        await load()
    }
}

private struct MessageRow: View {
    let message: WatchMessage
    let showsSender: Bool
    let onRetry: () -> Void

    var body: some View {
        HStack {
            if message.isOutgoing { Spacer(minLength: 12) }
            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 2) {
                if showsSender, let sender = message.senderName {
                    Text(sender).font(.caption2.bold()).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(message.text)
                    .font(.caption)
                    .padding(8)
                    .background(message.isOutgoing ? Color.accentColor : Color.gray.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(message.isOutgoing ? .white : .primary)
                footer
            }
            if !message.isOutgoing { Spacer(minLength: 12) }
        }
    }

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: 4) {
            Text(message.timestamp, format: .dateTime.hour().minute())
            if let hops = message.hopCount, hops > 0 {
                Text(hops == 1 ? "1 hop" : "\(hops) hops")
            }
            if let delivery = message.delivery {
                if delivery == .failed {
                    Button(action: onRetry) {
                        Label("Retry", systemImage: "exclamationmark.arrow.circlepath")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.red)
                } else {
                    Image(systemName: delivery.symbolName)
                        .accessibilityLabel(delivery.label)
                }
            }
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
    }
}

private extension WatchDeliveryState {
    var symbolName: String {
        switch self {
        case .queued: "iphone.and.arrow.forward"
        case .sending: "clock"
        case .sent: "checkmark"
        case .heard: "antenna.radiowaves.left.and.right"
        case .delivered: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle"
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .queued: "Waiting for iPhone"
        case .sending: "Sending"
        case .sent: "Sent"
        case .heard: "Heard by a repeater"
        case .delivered: "Delivered"
        case .failed: "Failed"
        }
    }
}
