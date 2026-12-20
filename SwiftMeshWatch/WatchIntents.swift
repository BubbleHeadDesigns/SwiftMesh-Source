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

struct WatchSendMeshMessageIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Mesh Message"
    static let description = IntentDescription("Sends a message to a SwiftMesh channel or contact.")

    @Parameter(title: "Conversation", description: "A channel or contact name, as shown in SwiftMesh.")
    var conversation: String

    @Parameter(title: "Message")
    var message: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let client = WatchConnectivityClient.shared
        await client.waitUntilActivated()
        let wanted = conversation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let chat = client.chats.first(where: { $0.title.caseInsensitiveCompare(wanted) == .orderedSame })
            ?? client.chats.first(where: { $0.title.localizedCaseInsensitiveContains(wanted) })
        else {
            return .result(dialog: "There's no conversation called \(wanted).")
        }
        switch await client.send(text: message, threadKey: chat.threadKey) {
        case .sent: return .result(dialog: "Sent to \(chat.title).")
        case .queued: return .result(dialog: "Your iPhone isn't reachable. It'll send to \(chat.title) when it's back.")
        case .failed: return .result(dialog: "Couldn't send. Check that your iPhone is connected to the node.")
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
            phrases: ["Send a \(.applicationName) message"],
            shortTitle: "Send Message",
            systemImageName: "bubble.left.fill"
        )
    }
}
