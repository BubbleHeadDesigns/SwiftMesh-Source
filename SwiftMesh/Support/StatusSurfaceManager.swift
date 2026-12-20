//
//  StatusSurfaceManager.swift
//  SwiftMesh
//
//  Drives Live Activity + Dynamic Island status surfaces from app-side events.
//

#if os(iOS) && canImport(ActivityKit)
@preconcurrency import ActivityKit
import Foundation

@MainActor
final class StatusSurfaceManager {
    static let shared = StatusSurfaceManager()

    private var activity: Activity<MeshStatusActivityAttributes>?
    private var lastUpdated: Date = .distantPast

    /// The most recently requested snapshot, applied by `drainPending()`.
    /// A burst of messages (e.g. draining several queued messages right
    /// after reconnecting) used to fire one unstructured `Task` per
    /// message, each independently `await`ing `Activity.update(using:)`
    /// with no ordering guarantee between them — confirmed live: the
    /// Live Activity could end up showing an EARLIER message's state
    /// (sometimes the very first "No messages yet") if that Task's await
    /// happened to resolve after a later one's, even though the app's own
    /// message list was already fully up to date. Collapsing every
    /// request down to "the latest one wins" and applying updates one at
    /// a time removes that race entirely.
    private var pendingSnapshots: [DeviceWidgetSnapshot]?
    private var isDraining = false

    func syncWith(snapshots: [DeviceWidgetSnapshot]) async {
        pendingSnapshots = snapshots
        await drainPending()
    }

    private func drainPending() async {
        guard !isDraining else { return }
        isDraining = true
        defer { isDraining = false }

        while let snapshots = pendingSnapshots {
            pendingSnapshots = nil

            guard WidgetSnapshotStore.isLiveActivityEnabled else {
                await endIfNeeded()
                continue
            }

            // The user can swipe the activity away and iOS ends it after
            // about 8 hours. Updates to an ended activity go nowhere, so
            // drop the reference and start a new one instead.
            if let current = activity, current.activityState == .ended || current.activityState == .dismissed {
                activity = nil
            }

            let state = makeState(from: snapshots)
            let now = Date()
            let previous = activity?.content.state
            // Compare everything except the build time, which always differs.
            var comparable = state
            comparable.updatedAt = previous?.updatedAt ?? state.updatedAt
            let shouldUpdate = now.timeIntervalSince(lastUpdated) > 10 ||
                previous == nil ||
                previous != comparable
            guard shouldUpdate else {
                continue
            }

            if activity == nil {
                await start(with: state)
            } else {
                await updateCurrent(to: state)
            }
            lastUpdated = now
        }
    }

    private func start(with state: MeshStatusActivityAttributes.ContentState) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        // End any activities left over from a previous app session. After a
        // crash or forced kill the in-memory `activity` reference is gone, but
        // the system can still have the old instance running — `activities` is
        // the only reliable way to find it. Without this, each new launch
        // stacks a fresh activity on top of the previous one, leaving multiple
        // visible on the lock screen simultaneously.
        for orphan in Activity<MeshStatusActivityAttributes>.activities {
            await orphan.end(nil, dismissalPolicy: .immediate)
        }

        let title = state.totalDevices > 0 ? "SwiftMesh" : "Mesh Status"
        let attributes = MeshStatusActivityAttributes(title: title)
        // 120s made iOS dim the surface almost immediately on a quiet mesh;
        // status that is minutes old is still meaningful here.
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(15 * 60))
        do {
            activity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
        } catch {
            #if DEBUG
            print("StatusSurfaceManager: failed to start activity: \(error)")
            #endif
        }
    }

    private func updateCurrent(to state: MeshStatusActivityAttributes.ContentState) async {
        guard let activity else { return }
        await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(15 * 60)))
    }

    private func endIfNeeded() async {
        // Ends every SwiftMesh activity, not just this process's
        // reference: one started before a relaunch would otherwise stay on
        // the Lock Screen after Live Activities are turned off.
        let running = Activity<MeshStatusActivityAttributes>.activities
        guard activity != nil || !running.isEmpty else { return }
        let finalState = MeshStatusActivityAttributes.ContentState(
                summary: "Disabled",
                detailLine: "Status surfaces are currently disabled.",
                isConnected: false,
                unreadCount: 0,
                totalDevices: 0,
                updatedAt: Date()
        )
        let finalContent = ActivityContent(state: finalState, staleDate: nil)
        for item in running {
            await item.end(finalContent, dismissalPolicy: .immediate)
        }
        if let activity, !running.contains(where: { $0.id == activity.id }) {
            await activity.end(finalContent, dismissalPolicy: .immediate)
        }
        self.activity = nil
    }

    private func makeState(from snapshots: [DeviceWidgetSnapshot]) -> MeshStatusActivityAttributes.ContentState {
        // Plain `+` traps on overflow, and `unreadCount` comes straight off
        // a decoded, persisted (UserDefaults/App Group) snapshot — a
        // version mismatch or corrupted value there shouldn't be able to
        // crash the whole app over a Live Activity summary number.
        // Confirmed live via a TestFlight crash report: "Swift runtime
        // failure: arithmetic overflow" at exactly this reduce.
        let totalUnread = snapshots.reduce(0) { partial, snapshot in
            let (sum, overflowed) = partial.addingReportingOverflow(max(0, snapshot.unreadCount))
            return overflowed ? Int.max : sum
        }
        let totalDevices = snapshots.count

        // Exactly one device ever connects at a time by design — a count
        // of "how many of several saved devices are connected" is always
        // 0 or 1 and tells the user nothing ("1 of 3 nodes connected"
        // confirmed live as actively confusing, not just unhelpful, since
        // it reads as if more than one COULD be). Lead with WHICH device
        // (if any) is actually connected, falling back to whichever saved
        // device was active most recently so a glance still says
        // something concrete while reconnecting rather than going blank.
        let active = snapshots.first(where: \.isConnected)
            ?? snapshots.max(by: { $0.updatedAt < $1.updatedAt })

        let summary: String = if let active {
            "\(active.displayName) · \(active.isConnected ? "Connected" : "Not Connected")"
        } else {
            "No devices added"
        }

        // The active device's own latest message — the one thing a
        // lock-screen glance is actually for.
        let preview = active?.lastMessagePreview?.isEmpty == false ? active?.lastMessagePreview : nil
        let activeUnread = active?.unreadCount ?? 0

        let detail: String = if let preview {
            activeUnread > 0 ? "\(activeUnread) unread · \(preview)" : preview
        } else if activeUnread > 0 {
            "\(activeUnread) unread messages"
        } else {
            "No messages yet"
        }

        // Other saved devices (not the active one) with unread mail
        // waiting — genuinely useful ("3 unread on Repeater B"), unlike
        // the connected/disconnected tally this replaced. Capped at 3 to
        // keep the ActivityKit payload small.
        let otherLines = snapshots
            .filter { $0.profileID != active?.profileID && $0.unreadCount > 0 }
            .sorted { $0.unreadCount > $1.unreadCount }
            .prefix(3)
            .map {
                MeshStatusActivityAttributes.DeviceStatusLine(
                    profileID: $0.profileID,
                    name: $0.displayName,
                    unreadCount: $0.unreadCount
                )
            }

        return MeshStatusActivityAttributes.ContentState(
            summary: summary,
            detailLine: detail,
            isConnected: active?.isConnected ?? false,
            unreadCount: totalUnread,
            totalDevices: totalDevices,
            updatedAt: Date(),
            latestPreview: preview,
            batteryMillivolts: active?.batteryMillivolts,
            contactCount: active?.contactCount ?? 0,
            repeaterCount: active?.repeaterCount ?? 0,
            deviceLines: Array(otherLines),
            nodeName: active?.displayName,
            latitude: active?.latitude,
            longitude: active?.longitude,
            lastSender: preview == nil ? nil : active?.lastMessageSender,
            lastConversation: preview == nil ? nil : active?.lastMessageConversation,
            lastKind: preview == nil ? nil : active?.lastMessageKind,
            lastBody: preview == nil ? nil : active?.lastMessageBody,
            lastMessageAt: preview == nil ? nil : active?.updatedAt,
            rssi: active?.rssi,
            snr: active?.snr,
            noiseFloor: active?.noiseFloor,
            nodesHeardLastHour: active?.nodesHeardLastHour
        )
    }
}
#endif
