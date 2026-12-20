//
//  MessageAutomation.swift
//  SwiftMesh
//
//  Settings › Message Automations: rules that act on incoming messages —
//  "when Summit posts in #weather", "when anyone says 'net check'" — by
//  alerting (even in a muted conversation) and/or running a shortcut with
//  the message text as its input.
//
//  The Shortcuts app has no way for an app to add its own automation
//  triggers, so the trigger lives here and hands off to Shortcuts. On the
//  Mac the shortcut runs right away. iOS doesn't let a background app
//  start a shortcut, so there it runs at once only while SwiftMesh is open;
//  otherwise the alert offers to run it.
//

import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct MessageAutomationRule: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var isEnabled = true
    /// Sender to match: a contact's name, a room post's author, or the
    /// "Name:" a channel message starts with. Empty matches anyone.
    var fromName = ""
    /// Optional so rules saved before this existed still decode (as `.is`).
    var fromMatchMode: FromMatch? = nil
    /// Limits the rule to one conversation on one radio; nil for any.
    var conversation: Conversation?
    /// Word or phrase the message must contain, ignoring case. Empty
    /// matches any text.
    var keyword = ""
    var alert = true
    /// Exact name of a shortcut in the Shortcuts app. Empty runs nothing.
    var shortcutName = ""

    enum FromMatch: String, Codable, CaseIterable, Sendable {
        /// The whole name, e.g. "Summit Base".
        case `is`
        /// Part of the name, e.g. "STS" in "MeshCore-⚓STS T096".
        case contains
    }

    var fromMatch: FromMatch {
        get { fromMatchMode ?? .is }
        set { fromMatchMode = newValue }
    }

    struct Conversation: Codable, Hashable, Sendable {
        var profileID: String
        /// PersistedMessage.threadID.
        var threadID: String
        var name: String
    }

    var runsShortcut: Bool { !shortcutName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Whether an incoming message triggers this rule. `senderName` is nil
    /// when the sender is unknown (an unlabeled channel message).
    func matches(senderName: String?, profileID: String, threadID: String, text: String) -> Bool {
        guard isEnabled, alert || runsShortcut else { return false }
        if let conversation, conversation.profileID != profileID || conversation.threadID != threadID {
            return false
        }
        let wantedSender = Self.normalized(fromName)
        if !wantedSender.isEmpty {
            guard let senderName else { return false }
            let sender = Self.normalized(senderName)
            switch fromMatch {
            case .is: guard sender == wantedSender else { return false }
            case .contains: guard sender.contains(wantedSender) else { return false }
            }
        }
        let wantedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !wantedKeyword.isEmpty,
           text.range(of: wantedKeyword, options: [.caseInsensitive, .diacriticInsensitive]) == nil {
            return false
        }
        return true
    }

    /// Case, accents, a leading "#" or "@" and extra spaces don't matter.
    static func normalized(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#@").union(.whitespacesAndNewlines))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// The URL that runs `shortcutName` with `input` as its text input.
    static func shortcutURL(name: String, input: String) -> URL? {
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        components.queryItems = [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "input", value: "text"),
            URLQueryItem(name: "text", value: input),
        ]
        return components.url
    }
}

enum MessageAutomationStore {
    private static let key = "messageAutomationRules"

    static func rules() -> [MessageAutomationRule] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([MessageAutomationRule].self, from: data)) ?? []
    }

    static func setRules(_ rules: [MessageAutomationRule]) {
        guard let data = try? JSONEncoder().encode(rules) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

@MainActor
enum MessageAutomationRunner {
    /// Called by MessagingCenter for each new incoming message, after it's
    /// stored.
    /// - Parameters:
    ///   - isBacklog: The radio is handing over what it heard while
    ///     disconnected (MessagingCenter folds those into one summary
    ///     notification). Rules sit those out: twenty replayed posts
    ///     shouldn't mean twenty alerts and twenty shortcut runs. Judged by
    ///     this device, not the sender's clock, which may be unset.
    ///   - alreadyNotified: The ordinary message notification was posted,
    ///     so an alert-only rule doesn't post a second banner for the same
    ///     message; a rule holding a shortcut still does, since that alert
    ///     is how the shortcut runs from the background.
    static func handle(
        senderName: String?,
        conversationName: String,
        text: String,
        isBacklog: Bool,
        alreadyNotified: Bool,
        info: MessageNotificationInfo
    ) {
        guard !isBacklog else { return }
        let matched = MessageAutomationStore.rules().filter {
            $0.matches(senderName: senderName, profileID: info.deviceProfileID, threadID: info.threadID, text: text)
        }
        for rule in matched {
            let shortcut = rule.runsShortcut ? rule.shortcutName.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            var ranShortcut = false
            if let shortcut, canOpenURLsNow, let url = MessageAutomationRule.shortcutURL(name: shortcut, input: text) {
                open(url)
                ranShortcut = true
            }
            // Without an alert a backgrounded iPhone would drop the
            // shortcut silently, so it still gets one, offering to run it.
            let holdsShortcut = shortcut != nil && !ranShortcut
            if (rule.alert && !alreadyNotified) || holdsShortcut {
                NotificationManager.shared.postAutomationAlert(
                    ruleName: rule.name,
                    senderName: senderName,
                    conversationName: conversationName,
                    text: text,
                    info: info,
                    pendingShortcut: ranShortcut ? nil : shortcut
                )
            }
        }
    }

    /// Opens the shortcut an automation alert was holding, after a tap.
    static func runShortcut(named name: String, input: String) {
        guard let url = MessageAutomationRule.shortcutURL(name: name, input: input) else { return }
        open(url)
    }

    private static var canOpenURLsNow: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .active
        #else
        true
        #endif
    }

    private static func open(_ url: URL) {
        #if os(iOS)
        UIApplication.shared.open(url)
        #elseif os(macOS)
        NSWorkspace.shared.open(url)
        #endif
    }
}
