//
//  WatchConnectivityClient.swift
//  SwiftMeshWatch
//
//  The Watch side of the phone/Watch bridge — see
//  SwiftMesh/Services/WatchConnectivityService.swift for the full
//  architecture note (the Watch has no mesh session of its own; every
//  fetch/send relays through the phone's already-connected session).
//

import Foundation
import WatchConnectivity
import Observation
import WidgetKit

@MainActor
@Observable
final class WatchConnectivityClient: NSObject {
    /// One per process: the app and its App Intents share the same session.
    static let shared = WatchConnectivityClient()
    private var isActivated = false

    /// Seeded from the cache so the list isn't empty while the phone is away.
    private(set) var chats: [WatchChatSummary] = WatchCache.loadChats()
    private(set) var isPhoneReachable = false
    /// The phone's canned messages, offered as quick replies.
    private(set) var cannedMessages: [String] = []
    /// The latest status from the phone, seeded from the saved copy so the
    /// status page has something to show before the phone answers.
    private(set) var status: WatchStatusSummary? = WatchStatusSnapshotStore.load()

    private let session: WCSession? = WCSession.isSupported() ? .default : nil

    func activate() {
        guard let session, !isActivated else { return }
        isActivated = true
        session.delegate = self
        session.activate()
    }

    /// The thread's recent messages from the phone, or the cached copy (with
    /// `isLive` false) when the phone can't be reached.
    func fetchMessages(threadKey: String) async -> (messages: [WatchMessage], isLive: Bool) {
        let cached = { (WatchCache.loadMessages(threadKey: threadKey), false) }
        guard let session, session.isReachable else { return cached() }
        let reply = await Self.exchange(Message([WatchRequestKey.type: WatchRequestType.fetchMessages, WatchRequestKey.threadKey: threadKey]))
        guard let fetched = (reply?.values[WatchRequestKey.messages] as? Data)
            .flatMap({ try? JSONDecoder().decode([WatchMessage].self, from: $0) })
        else { return cached() }
        WatchCache.saveMessages(fetched, threadKey: threadKey)
        return (fetched, true)
    }

    enum SendResult {
        case sent
        /// Handed to WatchConnectivity to deliver when the phone is back.
        case queued
        case failed
    }

    enum ReportResult { case accepted, failed, unconfirmed }

    /// Never retry a time-sensitive report after a lost reply. The phone
    /// may already have submitted it to the radio.
    func sendReport(text: String, threadKey: String) async -> ReportResult {
        guard let session, session.activationState == .activated, session.isReachable else { return .failed }
        let request = Message([
            WatchRequestKey.type: WatchRequestType.sendMessage,
            WatchRequestKey.threadKey: threadKey,
            WatchRequestKey.text: text
        ])
        guard let reply = await Self.exchange(request),
              let sent = reply.values[WatchRequestKey.sent] as? Bool else { return .unconfirmed }
        return sent ? .accepted : .failed
    }

    /// Sends now when the phone is reachable; otherwise queues the message
    /// with `transferUserInfo`, which the system delivers to the phone (even
    /// in the background) once it's in range again.
    func send(text: String, threadKey: String) async -> SendResult {
        guard let session, session.activationState == .activated else { return .failed }
        let request: [String: Any] = [
            WatchRequestKey.type: WatchRequestType.sendMessage,
            WatchRequestKey.threadKey: threadKey,
            WatchRequestKey.text: text
        ]
        guard session.isReachable else {
            guard MECPReport.canQueueFromWatch(text) else { return .failed }
            session.transferUserInfo(request)
            return .queued
        }
        guard let reply = await Self.exchange(Message(request)) else {
            guard MECPReport.canQueueFromWatch(text) else { return .failed }
            session.transferUserInfo(request)
            return .queued
        }
        // The phone answered and couldn't send (no node connected, say):
        // queuing would only send it later without the user knowing.
        return (reply.values[WatchRequestKey.sent] as? Bool) == true ? .sent : .failed
    }

    /// Waits briefly for WatchConnectivity to finish activating, for an
    /// App Intent that runs right after a cold launch.
    func waitUntilActivated(timeout: Duration = .seconds(3)) async {
        activate()
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while session?.activationState != .activated, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Recently heard nodes from the phone; nil when it can't be reached.
    func fetchNodes() async -> WatchNodeList? {
        guard let session, session.isReachable else { return nil }
        let reply = await Self.exchange(Message([WatchRequestKey.type: WatchRequestType.fetchNodes]))
        return (reply?.values[WatchRequestKey.nodes] as? Data)
            .flatMap { try? JSONDecoder().decode(WatchNodeList.self, from: $0) }
    }

    /// Tells the phone the thread was read here, so its badge and unread
    /// counts clear too.
    func markRead(threadKey: String) {
        guard let session, session.isReachable else { return }
        let request = Message([WatchRequestKey.type: WatchRequestType.markRead, WatchRequestKey.threadKey: threadKey])
        Task { _ = await Self.exchange(request) }
    }

    func retry(messageID: String) async -> Bool {
        guard let session, session.isReachable else { return false }
        let reply = await Self.exchange(Message([WatchRequestKey.type: WatchRequestType.retry, WatchRequestKey.messageID: messageID]))
        return (reply?.values[WatchRequestKey.ok] as? Bool) ?? false
    }

    /// A WatchConnectivity message dictionary, boxed so it can cross into
    /// `exchange`. Built once and never mutated, so sharing it is safe.
    struct Message: @unchecked Sendable {
        let values: [String: Any]
        init(_ values: [String: Any]) { self.values = values }
    }

    /// Times out after 5 seconds to avoid hanging when no reply arrives.
    /// Sends one request and waits for the phone's reply (nil on error).
    ///
    /// Nonisolated on purpose. WatchConnectivity runs the reply and error
    /// handlers on its own background queue, and doesn't mark them
    /// Sendable, so a handler closure written inside this @MainActor class
    /// inherits main-actor isolation and Swift 6 traps the moment it's
    /// called off the main thread. That was the crash on a real watch:
    /// the simulator never hit it because no phone ever answered.
    nonisolated private static func exchange(_ message: Message) async -> Message? {
        let (replies, continuation) = AsyncStream<Message>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            continuation.finish()
        }
        defer {
            deadline.cancel()
            continuation.finish()
        }
        WCSession.default.sendMessage(message.values, replyHandler: { reply in
            continuation.yield(Message(reply))
            continuation.finish()
        }, errorHandler: { _ in
            continuation.finish()
        })
        var iterator = replies.makeAsyncIterator()
        return await iterator.next()
    }
}

extension WatchConnectivityClient: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let reachable = session.isReachable
        Task { @MainActor in self.isPhoneReachable = reachable }
        // The phone's most recent `updateApplicationContext` is delivered
        // here synchronously on activation, not through the delegate
        // callback below — without reading it the chat list stayed empty
        // after every cold launch until the phone's next push.
        if activationState == .activated, !session.receivedApplicationContext.isEmpty {
            apply(applicationContext: session.receivedApplicationContext)
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in self.isPhoneReachable = reachable }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        apply(applicationContext: applicationContext)
    }

    private nonisolated func apply(applicationContext: [String: Any]) {
        if let data = applicationContext[watchApplicationContextCannedKey] as? Data,
           let canned = try? JSONDecoder().decode([String].self, from: data) {
            Task { @MainActor in self.cannedMessages = canned }
        }
        if let data = applicationContext[watchApplicationContextChatsKey] as? Data,
           let chats = try? JSONDecoder().decode([WatchChatSummary].self, from: data) {
            WatchCache.saveChats(chats)
            Task { @MainActor in
                let namesChanged = self.chats.map(\.title) != chats.map(\.title)
                self.chats = chats
                // Siri matches "… message to <name>" against a snapshot of
                // the conversation names; refresh it when they change.
                if namesChanged { SwiftMeshWatchShortcuts.updateAppShortcutParameters() }
            }
        }
        // Persisted for the complication's own process to read (see
        // MeshWatchComplication.swift) — it has no WatchConnectivity
        // session of its own, so this app is the only place that ever
        // learns a fresh status and must hand it off via the shared file.
        if let data = applicationContext[watchApplicationContextStatusKey] as? Data,
           let status = try? JSONDecoder().decode(WatchStatusSummary.self, from: data) {
            // Only ask WidgetKit for a reload when something the complication
            // actually displays changed. The phone already suppresses
            // no-change pushes, but this is the side that pays for a reload
            // (WidgetKit's daily budget is small), so it checks too.
            let previous = WatchStatusSnapshotStore.load()
            WatchStatusSnapshotStore.save(status)
            Task { @MainActor in self.status = status }
            if status.complicationDiffers(from: previous) {
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
    }
}
