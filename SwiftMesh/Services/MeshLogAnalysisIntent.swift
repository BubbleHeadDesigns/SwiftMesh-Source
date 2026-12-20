//
//  MeshLogAnalysisIntent.swift
//  SwiftMesh
//
//  Deterministic intents (status/analysis/send) work everywhere the app
//  does — App Intents and AppShortcutsProvider have existed since iOS 16,
//  well under SwiftMesh's iOS 18/macOS 15 floor, and classic Siri can run
//  any of them with no Apple Intelligence involved at all. These used to
//  all be gated at iOS/macOS 26.0, so a phone on anything older got NONE of
//  them, not just the AI-narrated parts — MeshLogAnalysisService.analyze()
//  already had a deterministic fallback for exactly this case, but nothing
//  could reach it. AskAboutMeshIntent is the one genuine exception: an
//  open-ended question has no deterministic answer, so it stays gated to
//  where SystemLanguageModel is actually available.
//

#if canImport(AppIntents)
import AppIntents

struct AnalyzeMeshHealthIntent: AppIntent {
    static let title: LocalizedStringResource = "Analyze Mesh Health"
    static let description = IntentDescription("Summarizes the locally retained SwiftMesh diagnostics and repeater logs.")
    /// Reads retained logs; must not answer from a locked device.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard MeshLogAnalysisService.isEnabled else {
            return .result(dialog: "Siri mesh analysis is disabled in SwiftMesh Settings.")
        }
        let analysis = await MeshLogAnalysisService.shared.analyze()
        return .result(dialog: IntentDialog(stringLiteral: analysis.spokenSummary))
    }
}

/// Genuinely needs Apple Intelligence — there's no deterministic answer to
/// an arbitrary question the way there is for a fixed health summary — so
/// this intent (and its shortcut phrase below) only registers where
/// `SystemLanguageModel` is actually available.
@available(iOS 26.0, macOS 26.0, *)
struct AskAboutMeshIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask About Mesh"
    static let description = IntentDescription("Ask a free-form question about your SwiftMesh diagnostics, answered on-device using the system's on-device language model.")
    /// Reads retained logs; must not answer from a locked device.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Question") var question: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let answer = await MeshLogAnalysisService.shared.answer(question: question)
        return .result(dialog: IntentDialog(stringLiteral: answer))
    }
}

/// A read-only shortcut that works from the shared widget snapshot. Unlike a
/// mesh transmission, it does not require iOS to keep a Bluetooth companion
/// session alive in the background.
struct CheckMeshStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Mesh Status"
    static let description = IntentDescription("Reports SwiftMesh connection and unread-message status from its latest local snapshot.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let snapshots = LiveStatusSnapshots.current()
        guard !snapshots.isEmpty else {
            return .result(dialog: "SwiftMesh has no saved device status yet. Open the app and connect a node first.")
        }
        let connected = snapshots.filter(\.isConnected).count
        let unread = snapshots.reduce(0) { $0 + $1.unreadCount }
        let deviceWord = snapshots.count == 1 ? "device" : "devices"
        let unreadWord = unread == 1 ? "unread message" : "unread messages"
        return .result(dialog: "\(connected) of \(snapshots.count) \(deviceWord) connected, with \(unread) \(unreadWord).")
    }
}

/// Returns a real Int (not just spoken dialog) so a Shortcuts automation can
/// branch on it (e.g. "if unread count > 0"), reading the same
/// WidgetSnapshotStore snapshot CheckMeshStatusIntent uses above.
struct GetUnreadMessageCountIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Unread Mesh Message Count"
    static let description = IntentDescription("Returns the total unread message count across all SwiftMesh devices from the latest local snapshot.")

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let unread = LiveStatusSnapshots.current().reduce(0) { $0 + $1.unreadCount }
        let word = unread == 1 ? "unread message" : "unread messages"
        return .result(value: unread, dialog: "\(unread) \(word).")
    }
}

/// Same rationale as GetUnreadMessageCountIntent above — a typed Bool a
/// Shortcuts automation can use in a conditional, not just spoken dialog.
struct IsMeshConnectedIntent: AppIntent {
    static let title: LocalizedStringResource = "Is Mesh Connected"
    static let description = IntentDescription("Returns whether any SwiftMesh device is currently connected, from the latest local snapshot.")

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let connected = LiveStatusSnapshots.current().contains { $0.isConnected }
        return .result(value: connected, dialog: connected ? "Yes, connected." : "No, not connected.")
    }
}

/// Sends a flood advertisement through the companion currently connected to
/// the foreground SwiftMesh app. A shortcut cannot retain or recreate a BLE
/// session by itself, so a missing live connection is reported as a failure.
struct SendMeshAdvertisementIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Mesh Advertisement"
    static let description = IntentDescription("Broadcasts an advertisement through the connected SwiftMesh companion.")
    static var openAppWhenRun: Bool { true }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        if await DeviceHub.sendForegroundAdvertisement(flood: true) {
            return .result(dialog: "SwiftMesh sent a flood advertisement.")
        }
        return .result(dialog: "Open SwiftMesh and connect a node before sending an advertisement.")
    }
}

/// Sends a direct message through the companion currently connected to the
/// foreground app. `recipient` resolves through MeshContactEntityQuery
/// (backed by MeshDirectoryStore) so Siri/Shortcuts can pick a saved
/// contact by name instead of requiring a pasted public-key hex.
struct SendMeshDirectMessageIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Mesh Message"
    static let description = IntentDescription("Sends a direct message through the currently connected SwiftMesh companion.")
    static var openAppWhenRun: Bool { true }

    @Parameter(title: "Recipient") var recipient: MeshContactEntity
    @Parameter(title: "Message") var message: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return .result(dialog: "Enter a message to send.")
        }
        guard MeshMessageLimits.isWithinLimit(text) else {
            return .result(dialog: "That message is too long for the mesh — keep it to \(MeshMessageLimits.maxTextBytes) bytes.")
        }
        if await DeviceHub.sendForegroundDirectMessage(text: text, toPublicKeyHex: recipient.publicKeyHex, onlyIfActiveProfileIs: recipient.profileID) {
            return .result(dialog: "SwiftMesh queued your direct message to \(recipient.name).")
        }
        return .result(dialog: "Open SwiftMesh, connect a node, and confirm \(recipient.name) is a contact on the currently connected device before sending.")
    }
}

/// Sends a channel message the same way SendMeshDirectMessageIntent sends a
/// direct message, resolving `channel` through MeshChannelEntityQuery.
struct SendMeshChannelMessageIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Mesh Channel Message"
    static let description = IntentDescription("Sends a message to a joined channel through the currently connected SwiftMesh companion.")
    static var openAppWhenRun: Bool { true }

    @Parameter(title: "Channel") var channel: MeshChannelEntity
    @Parameter(title: "Message") var message: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return .result(dialog: "Enter a message to send.")
        }
        guard MeshMessageLimits.isWithinLimit(text) else {
            return .result(dialog: "That message is too long for the mesh — keep it to \(MeshMessageLimits.maxTextBytes) bytes.")
        }
        if await DeviceHub.sendForegroundChannelMessage(text: text, channelIndex: channel.index, onlyIfActiveProfileIs: channel.profileID) {
            return .result(dialog: "SwiftMesh queued your message to \(channel.name).")
        }
        return .result(dialog: "Open SwiftMesh, connect a node, and confirm \(channel.name) is still joined on the currently connected device before sending.")
    }
}

struct SwiftMeshAppShortcuts: AppShortcutsProvider {
    nonisolated(unsafe) static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AnalyzeMeshHealthIntent(),
            phrases: ["Analyze my mesh health in \(.applicationName)"],
            shortTitle: "Analyze Mesh Health",
            systemImageName: "wave.3.right"
        )
        AppShortcut(
            intent: CheckMeshStatusIntent(),
            phrases: ["Check my mesh status in \(.applicationName)", "What is my mesh status in \(.applicationName)"],
            shortTitle: "Mesh Status",
            systemImageName: "antenna.radiowaves.left.and.right"
        )
        AppShortcut(
            intent: GetUnreadMessageCountIntent(),
            phrases: ["How many unread mesh messages in \(.applicationName)"],
            shortTitle: "Unread Mesh Count",
            systemImageName: "envelope.badge"
        )
        AppShortcut(
            intent: IsMeshConnectedIntent(),
            phrases: ["Is my mesh node connected in \(.applicationName)"],
            shortTitle: "Mesh Connected?",
            systemImageName: "checkmark.circle"
        )
        AppShortcut(
            intent: SendMeshAdvertisementIntent(),
            phrases: ["Send a mesh advertisement in \(.applicationName)", "Advertise my node in \(.applicationName)"],
            shortTitle: "Send Advertisement",
            systemImageName: "dot.radiowaves.left.and.right"
        )
        AppShortcut(
            intent: SendMeshDirectMessageIntent(),
            phrases: [
                "Send a mesh message to \(\.$recipient) in \(.applicationName)",
                "Send a mesh message in \(.applicationName)"
            ],
            shortTitle: "Send Mesh Message",
            systemImageName: "paperplane"
        )
        AppShortcut(
            intent: SendMeshChannelMessageIntent(),
            phrases: [
                "Send a mesh channel message to \(\.$channel) in \(.applicationName)",
                "Send a mesh channel message in \(.applicationName)"
            ],
            shortTitle: "Send Channel Message",
            systemImageName: "megaphone"
        )
        if #available(iOS 26.0, macOS 26.0, *) {
            // `question` is a free-form String, and AppShortcut phrases only
            // allow interpolating AppEntity/AppEnum parameters (the system
            // needs an enumerable value to disambiguate) — so the phrase
            // stays fixed and Siri fills `question` in conversationally.
            AppShortcut(
                intent: AskAboutMeshIntent(),
                phrases: [
                    "Ask \(.applicationName) about my mesh",
                    "Ask \(.applicationName) a mesh question"
                ],
                shortTitle: "Ask About Mesh",
                systemImageName: "questionmark.bubble"
            )
        }
    }
}
#endif
