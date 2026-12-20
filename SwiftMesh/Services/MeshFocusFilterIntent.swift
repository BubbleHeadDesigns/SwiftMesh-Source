//
//  MeshFocusFilterIntent.swift
//  SwiftMesh
//
//  A Focus Filter (Settings > Focus > [a Focus] > Add Filter > SwiftMesh) —
//  distinct from the in-app per-conversation notification levels
//  (ConversationNotificationLevel). This is coarser and system-driven: it
//  silences or allows every SwiftMesh message notification for the
//  duration of whichever Focus the person attaches it to, without the app
//  needing to run or check anything itself. The mechanism is entirely
//  declarative — NotificationManager tags every posted notification with
//  `filterCriteria`, and the system evaluates `appContext`'s predicate
//  against that tag whenever this Focus is active. There's no in-app
//  "is a Focus currently on" check anywhere; the OS does the suppression.
//

#if canImport(AppIntents)
import AppIntents

struct MeshFocusFilterIntent: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "SwiftMesh Notifications"
    static let description = IntentDescription("Silence or allow SwiftMesh message notifications while this Focus is on.")

    @Parameter(title: "Silence Message Notifications", default: true)
    var silenceNotifications: Bool

    var appContext: FocusFilterAppContext {
        FocusFilterAppContext(notificationFilterPredicate: NSPredicate(value: !silenceNotifications))
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: silenceNotifications ? "Silence Messages" : "Allow Messages")
    }

    func perform() async throws -> some IntentResult {
        .result()
    }
}
#endif
