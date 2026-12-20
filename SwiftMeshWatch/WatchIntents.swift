//
//  WatchIntents.swift
//  SwiftMeshWatch
//
//  Siri, Shortcuts and Action button (Apple Watch Ultra) entry points on
//  the watch itself. Status reads the snapshot the phone last pushed; the
//  message intent relays through the phone like everything else here.
//

import AppIntents
import Observation

/// Which page the watch app shows, so an intent can open a specific one.
@MainActor
@Observable
final class WatchNavigation {
    static let shared = WatchNavigation()

    enum Page: Hashable { case chats, nodes, status, sos }
    var page: Page = .chats
}

// App Store Connect rejects intent descriptions that name Apple products
// (ITMS-90626: "cannot contain 'apple'", "'iphone'"), so these say what
// the intent does without them.
struct OpenMeshSOSIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Mesh SOS"
    static let description = IntentDescription("Opens SwiftMesh's emergency report screen.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        WatchNavigation.shared.page = .sos
        return .result()
    }
}

struct WatchMeshStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Mesh Status"
    static let description = IntentDescription("Says whether your MeshCore node is connected and how many messages are unread.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let status = WatchStatusSnapshotStore.load() else {
            return .result(dialog: "SwiftMesh hasn't heard from your iPhone yet.")
        }
        guard status.isConnected, !status.isStale() else {
            return .result(dialog: "Your node isn't connected.")
        }
        let name = status.deviceDisplayName ?? String(localized: "Your node")
        var line = String(localized: "\(name) is connected with \(status.totalUnreadCount) unread.")
        if let percent = status.batteryPercent {
            line += " " + String(localized: "Battery about \(percent) percent.")
        }
        return .result(dialog: "\(line)")
    }
}

/// A channel or contact the phone has shared with the watch, so Siri can
/// match a spoken name ("… message to test") and offer a list to pick from.
/// The id is the phone's thread key ("channel:<index>" or the contact's
/// public key), which stays the same across launches.
struct MeshConversationEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Conversation"
    static let defaultQuery = MeshConversationQuery()

    let id: String
    @Property(title: "Name") var name: String
    var isChannel: Bool

    init(_ chat: WatchChatSummary) {
        id = chat.threadKey
        isChannel = chat.isChannel == true
        name = chat.title
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: isChannel ? "Channel" : "Contact",
            image: .init(systemName: isChannel ? "number" : "person.fill")
        )
    }
}

struct MeshConversationQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [MeshConversationEntity] {
        let chats = await MainActor.run { WatchConnectivityClient.shared.chats }
        let wanted = Set(identifiers)
        return chats.filter { wanted.contains($0.threadKey) }.map(MeshConversationEntity.init)
    }

    func entities(matching string: String) async throws -> [MeshConversationEntity] {
        let chats = await MainActor.run { WatchConnectivityClient.shared.chats }
        // Spoken channel names rarely include the "#".
        let wanted = string.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard !wanted.isEmpty else { return chats.map(MeshConversationEntity.init) }
        let exact = chats.filter { $0.title.trimmingCharacters(in: CharacterSet(charactersIn: "#")).caseInsensitiveCompare(wanted) == .orderedSame }
        let partial = chats.filter { $0.title.localizedCaseInsensitiveContains(wanted) && !exact.contains($0) }
        return (exact + partial).map(MeshConversationEntity.init)
    }

    /// Most recent first, which is the order the phone already sends.
    func suggestedEntities() async throws -> [MeshConversationEntity] {
        let chats = await MainActor.run { WatchConnectivityClient.shared.chats }
        return chats.prefix(20).map(MeshConversationEntity.init)
    }
}

struct WatchSendMeshMessageIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Mesh Message"
    static let description = IntentDescription("Sends a message to a SwiftMesh channel or contact.")

    @Parameter(
        title: "Conversation",
        description: "A channel or contact, as shown in SwiftMesh.",
        requestValueDialog: IntentDialog("Which channel or contact?")
    )
    var conversation: MeshConversationEntity

    @Parameter(title: "Message", requestValueDialog: IntentDialog("What's the message?"))
    var message: String

    /// On by default so Siri reads a dictated message back; turn it off in
    /// a shortcut that runs unattended.
    @Parameter(title: "Confirm Before Sending", default: true)
    var confirmBeforeSending: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Send \(\.$message) to \(\.$conversation)") {
            \.$confirmBeforeSending
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw $message.needsValueError("What's the message?")
        }
        let client = await MainActor.run { WatchConnectivityClient.shared }
        await client.waitUntilActivated()
        let name = conversation.name
        // Dictation can mishear, and a channel reaches everyone on it: read
        // the text back and send only on a yes. A "no" throws and ends the
        // intent here, before anything is sent.
        if confirmBeforeSending {
            try await requestConfirmation(
                actionName: .send,
                dialog: conversation.isChannel
                    ? IntentDialog("Send \"\(text)\" to everyone on \(name)?")
                    : IntentDialog("Send \"\(text)\" to \(name)?")
            )
        }
        switch await client.send(text: text, threadKey: conversation.id) {
        case .sent: return .result(value: true, dialog: "Sent to \(name).")
        case .queued: return .result(value: true, dialog: "Your iPhone isn't reachable. It'll send to \(name) when it's back.")
        case .failed: return .result(value: false, dialog: "Couldn't send. Check that your iPhone is connected to the node.")
        }
    }
}

struct SwiftMeshWatchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenMeshSOSIntent(),
            phrases: ["Open \(.applicationName) SOS", "\(.applicationName) emergency"],
            shortTitle: "Mesh SOS",
            systemImageName: "sos"
        )
        AppShortcut(
            intent: WatchMeshStatusIntent(),
            phrases: ["\(.applicationName) status", "Is \(.applicationName) connected"],
            shortTitle: "Mesh Status",
            systemImageName: "antenna.radiowaves.left.and.right"
        )
        AppShortcut(
            intent: WatchSendMeshMessageIntent(),
            phrases: [
                "Send a \(.applicationName) message",
                "Send a \(.applicationName) message to \(\.$conversation)",
                "Message \(\.$conversation) with \(.applicationName)",
            ],
            shortTitle: "Send Message",
            systemImageName: "bubble.left.fill"
        )
    }
}
