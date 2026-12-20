//
//  NotificationManager.swift
//  SwiftMesh
//
//  Local notifications for incoming messages, with a text-input Quick Reply
//  action. This is also how the Watch decision (docs/PLAN.md: "notification
//  mirroring with quick reply, not a standalone watchOS app") is satisfied:
//  watchOS mirrors an iPhone's actionable local notifications to a paired
//  Apple Watch automatically, rendering a `UNTextInputNotificationAction`
//  with the watch's native dictation/Scribble input, with no companion
//  watch target required. (This has not been confirmed on real hardware —
//  see docs/PLAN.md status note.)
//

import Foundation
import UserNotifications

enum NotificationCategory {
    static let message = "dev.swiftmesh.message"
    static let replyAction = "dev.swiftmesh.reply"
    static let markReadAction = "dev.swiftmesh.markRead"
}

/// Payload carried in a notification's `userInfo`, used to route a Quick
/// Reply action back to the right conversation without re-deriving it from
/// notification text.
struct MessageNotificationInfo: Codable {
    let deviceProfileID: String
    let threadID: String
    /// Direct message peer public key (hex), or nil for a channel thread.
    let peerPublicKeyHex: String?
    let channelIndex: UInt8?
}

@MainActor
final class NotificationManager {
    static let shared = NotificationManager()

    /// Tags every message notification for the Focus Filter defined in
    /// MeshFocusFilterIntent.swift — must match `SELF`'s implicit key there
    /// (the predicate is evaluated against whatever string this is set to).
    static let focusFilterCriteria = "dev.swiftmesh.messages"

    /// Set by `DeviceHub` once at launch; handles a Quick Reply action by
    /// routing the typed text back into `MessagingCenter.send`.
    var onQuickReply: ((MessageNotificationInfo, String) -> Void)?
    var onOpenThread: ((MessageNotificationInfo) -> Void)?
    var onMarkAsRead: ((MessageNotificationInfo) -> Void)?

    private let delegate = Delegate()

    private init() {
        UNUserNotificationCenter.current().delegate = delegate
        delegate.owner = self
        registerCategories()
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private func registerCategories() {
        let reply = UNTextInputNotificationAction(
            identifier: NotificationCategory.replyAction,
            title: "Reply",
            options: [],
            textInputButtonTitle: "Send",
            textInputPlaceholder: "Message"
        )
        let markRead = UNNotificationAction(
            identifier: NotificationCategory.markReadAction,
            title: "Mark as Read",
            options: []
        )
        let category = UNNotificationCategory(
            identifier: NotificationCategory.message,
            actions: [reply, markRead],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    /// How long a link may stay down before the reminder below fires. Long
    /// enough to ride out an ordinary walk out of range and back.
    static let connectionLostReminderDelay: TimeInterval = 10 * 60

    /// Schedules "SwiftMesh lost its connection" for `delay` from now. A
    /// scheduled local notification is delivered by the system even while
    /// the app is suspended, which is exactly when background receiving has
    /// stopped and nothing in the app can run to say so. Rescheduling for
    /// the same device replaces the pending one.
    func scheduleConnectionLostReminder(deviceProfileID: String, deviceName: String, delay: TimeInterval = connectionLostReminderDelay) {
        guard UserDefaults.standard.object(forKey: "notificationsEnabled") as? Bool ?? true else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Not receiving messages")
        content.body = String(localized: "SwiftMesh lost its connection to \(deviceName) and hasn't got it back. Open the app to reconnect.")
        content.sound = .default
        content.threadIdentifier = deviceProfileID
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(delay, 1), repeats: false)
        let request = UNNotificationRequest(
            identifier: Self.connectionLostReminderID(deviceProfileID),
            content: content,
            trigger: trigger
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// A message queued on the Apple Watch while the phone was away reached
    /// the phone but couldn't go out (no node connected, say). Without this
    /// the watch would have shown it as queued and then simply dropped it.
    func postWatchMessageNotSent(text: String) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Message from Apple Watch not sent")
        content.body = String(localized: "\"\(text)\" couldn't be sent. Connect your node and send it again.")
        content.sound = .default
        let request = UNNotificationRequest(identifier: "watch-not-sent:\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Cancels the reminder (link back up, or the user disconnected on purpose).
    func cancelConnectionLostReminder(deviceProfileID: String) {
        let id = Self.connectionLostReminderID(deviceProfileID)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }

    private static func connectionLostReminderID(_ deviceProfileID: String) -> String {
        "connection-lost:\(deviceProfileID)"
    }

    func postMessage(
        senderName: String,
        text: String,
        info: MessageNotificationInfo,
        sound: Bool,
        isMention: Bool = false,
        allowsReply: Bool = true,
        emergency: MECPReport? = nil
    ) {
        let content = UNMutableNotificationContent()
        // Prepend a bell indicator so mention banners are immediately
        // distinguishable from ordinary channel traffic in the notification
        // list and on the lock screen.
        content.title = isMention ? "🔔 \(senderName)" : senderName
        content.body = text
        // A summary ("N new messages since last connected") has no single
        // conversation to answer, so it gets no actions: its Reply button
        // used to accept text and then silently drop it.
        content.categoryIdentifier = allowsReply ? NotificationCategory.message : ""
        content.sound = sound ? .default : nil
        content.threadIdentifier = info.threadID
        if let emergency {
            // A real MAYDAY/URGENT: marked as an emergency in the title,
            // always audible, and time-sensitive so it breaks through Focus
            // and the summary (on iPhone and on a paired Apple Watch, where
            // it mirrors with its own prominent haptic).
            content.title = "🆘 \(emergency.severity.label) · \(senderName)"
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            content.relevanceScore = 1
        }
        // Tags every message notification for MeshFocusFilterIntent's Focus
        // Filter (Settings > Focus > a Focus > Add Filter > SwiftMesh) — the
        // system evaluates that intent's appContext predicate against this
        // value whenever the attached Focus is active, entirely outside
        // this app's own process.
        content.filterCriteria = Self.focusFilterCriteria
        if let data = try? JSONEncoder().encode(info) {
            content.userInfo = ["payload": String(data: data, encoding: .utf8) ?? ""]
        }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    fileprivate func handle(actionIdentifier: String, payloadString: String?, userText: String?) {
        guard
            let payloadString,
            let data = payloadString.data(using: .utf8),
            let info = try? JSONDecoder().decode(MessageNotificationInfo.self, from: data)
        else { return }

        switch actionIdentifier {
        case NotificationCategory.replyAction:
            if let userText {
                onQuickReply?(info, userText)
            }
        case UNNotificationDefaultActionIdentifier:
            onOpenThread?(info)
        case NotificationCategory.markReadAction:
            onMarkAsRead?(info)
        default:
            break
        }
    }

    /// `UNUserNotificationCenterDelegate` must be an `NSObject`; this thin
    /// class exists only to bridge into the `@MainActor` manager above.
    private final class Delegate: NSObject, UNUserNotificationCenterDelegate {
        weak var owner: NotificationManager?

        func userNotificationCenter(
            _ center: UNUserNotificationCenter,
            willPresent notification: UNNotification
        ) async -> UNNotificationPresentationOptions {
            [.banner, .list, .sound]
        }

        func userNotificationCenter(
            _ center: UNUserNotificationCenter,
            didReceive response: UNNotificationResponse
        ) async {
            let actionIdentifier = response.actionIdentifier
            let payloadString = response.notification.request.content.userInfo["payload"] as? String
            let userText = (response as? UNTextInputNotificationResponse)?.userText
            await owner?.handle(actionIdentifier: actionIdentifier, payloadString: payloadString, userText: userText)
        }
    }
}
