//
//  WatchConnectivityService.swift
//  SwiftMesh
//
//  Bridges the phone's currently-connected device to a paired Apple Watch
//  running SwiftMeshWatch — a real watchOS app (not just notification
//  mirroring), per the project's own Watch decision in docs/PLAN.md.
//  Architecture: the Watch has no BLE/serial companion session of its own;
//  it only ever talks to the phone over WatchConnectivity, which then
//  relays into the phone's own already-connected `MeshCoreSession` the
//  same way the Siri App Intents and the local REST API do
//  (DeviceHub.sendForeground*). This mirrors how virtually every chat
//  app's Watch companion works — it depends on the phone being reachable,
//  same as those do.
//
//  iOS only. watchOS has no direct BLE/serial companion story here, and
//  macOS has no Watch pairing at all.
//

#if os(iOS)
import Foundation
import SwiftData
import WatchConnectivity
import MeshCore

@MainActor
final class WatchConnectivityService: NSObject {
    static let shared = WatchConnectivityService()

    private weak var hub: DeviceHub?
    private var modelContext: ModelContext?
    private(set) var pushTask: Task<Void, Never>?
    /// What the Watch was last told, minus the per-tick `updatedAt`
    /// timestamp — see `pushCurrentContext`.
    private var lastPushedChats: [WatchChatSummary]?
    private var lastPushedStatusKey: StatusKey?
    private var lastPushedCanned: [String]?

    private struct StatusKey: Equatable {
        let isConnected: Bool
        let deviceDisplayName: String?
        let totalUnreadCount: Int
        /// Coarse so a battery wobbling by a few millivolts doesn't push.
        let batteryBucket: Int?
        let lastSender: String?
        let nodesHeardLastHour: Int?
    }

    func activate(hub: DeviceHub, modelContext: ModelContext) {
        self.hub = hub
        self.modelContext = modelContext
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        updatePushLoop()
    }

    private func updatePushLoop() {
        let session = WCSession.default
        updatePushLoop(available: session.activationState == .activated && session.isPaired && session.isWatchAppInstalled)
    }

    func updatePushLoop(available: Bool) {
        guard available else {
            pushTask?.cancel()
            pushTask = nil
            // A new installation needs a snapshot even if its contents match.
            lastPushedChats = nil
            return
        }
        guard pushTask == nil else { return }
        pushTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.pushCurrentContext()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private var lastPushAt = Date.distantPast
    private static let heartbeatInterval: TimeInterval = 45 * 60

    private func pushCurrentContext() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        // No paired Watch, or SwiftMeshWatch not installed on it: nothing
        // to talk to. Without this guard every 15 s tick still ran three
        // main-actor SwiftData fetches (one of them over the ENTIRE message
        // table) and an `updateApplicationContext` on every phone, Watch or
        // not — and SwiftMeshWatch is currently un-embedded from TestFlight
        // builds anyway (see CURRENT_WORK_HANDOFF.md).
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let chats = currentChatSummaries()
        let status = currentStatusSummary(chats: chats)
        let statusKey = StatusKey(
            isConnected: status.isConnected,
            deviceDisplayName: status.deviceDisplayName,
            totalUnreadCount: status.totalUnreadCount,
            batteryBucket: status.batteryPercent.map { $0 / 5 },
            lastSender: status.lastSender,
            nodesHeardLastHour: status.nodesHeardLastHour
        )
        // `updateApplicationContext` replaces the whole dictionary on every
        // call rather than merging, so both keys go together on every push.
        // But a push that only differs in `updatedAt` is pure cost: on the
        // Watch side each receipt rewrites the App-Group snapshot and calls
        // `reloadAllTimelines()`, and WidgetKit's daily reload budget was
        // being burned through in roughly 15 minutes of ticks. Skip when
        // neither the chat list nor the status fields actually changed.
        // An unchanged status is still re-sent every `heartbeatInterval`
        // so the complication can tell "still connected" from "the phone
        // app stopped updating" (WatchStatusSummary.isStale). That's about
        // 32 reloads a day, inside WidgetKit's budget.
        let canned = CannedMessageStore.shared.messages
        if lastPushedChats == chats, lastPushedStatusKey == statusKey, lastPushedCanned == canned,
           Date.now.timeIntervalSince(lastPushAt) < Self.heartbeatInterval { return }
        guard let encodedChats = try? JSONEncoder().encode(chats),
              let encodedStatus = try? JSONEncoder().encode(status),
              let encodedCanned = try? JSONEncoder().encode(canned)
        else { return }
        do {
            try session.updateApplicationContext([
                watchApplicationContextChatsKey: encodedChats,
                watchApplicationContextStatusKey: encodedStatus,
                watchApplicationContextCannedKey: encodedCanned
            ])
            lastPushedChats = chats
            lastPushedStatusKey = statusKey
            lastPushedCanned = canned
            lastPushAt = .now
        } catch {
            bleLog("WatchConnectivityService: updateApplicationContext failed: \(error)")
        }
    }

    private func currentStatusSummary(chats: [WatchChatSummary]) -> WatchStatusSummary {
        let connection = hub?.connections.first(where: { $0.state == .connected })
        // The same in-memory snapshot the widgets and Live Activity use.
        // Under App Lock it already withholds the sender.
        let snapshot = connection.flatMap { connection in
            LiveStatusSnapshots.current().first { $0.profileID == connection.profileID }
        }
        return WatchStatusSummary(
            isConnected: connection != nil,
            deviceDisplayName: connection?.displayName,
            totalUnreadCount: chats.reduce(0) { $0 + $1.unreadCount },
            updatedAt: .now,
            batteryMillivolts: snapshot?.batteryMillivolts,
            rssi: snapshot?.rssi,
            snr: snapshot?.snr,
            nodesHeardLastHour: snapshot?.nodesHeardLastHour,
            contactCount: snapshot?.contactCount,
            repeaterCount: snapshot?.repeaterCount,
            lastSender: snapshot?.lastMessageSender,
            lastMessageAt: snapshot?.lastMessageSender == nil ? nil : snapshot?.updatedAt
        )
    }

    /// Only the single currently-connected device — matching DeviceHub's
    /// own one-radio-at-a-time model, there's never an ambiguous "which
    /// device does the Watch mean" question to answer.
    private func currentChatSummaries() -> [WatchChatSummary] {
        guard let hub, let modelContext,
              let connection = hub.connections.first(where: { $0.state == .connected })
        else { return [] }
        let profileID = connection.profileID

        // Two bounded fetches instead of one over the whole message table
        // (confirmed live at 6,000+ rows on a busy mesh, every 15 s, on the
        // main actor): the most recent slice supplies each thread's last
        // message/preview, and the (small) unread set supplies the counts
        // and makes sure a thread with unread mail still appears even if
        // its last message fell outside the recent slice.
        var recentDescriptor = FetchDescriptor<PersistedMessage>(
            predicate: #Predicate<PersistedMessage> { $0.deviceProfileID == profileID && $0.isDeletedLocally == false && !$0.isKeywordFiltered },
            sortBy: [SortDescriptor(\.receivedAt, order: .reverse), SortDescriptor(\.id)]
        )
        recentDescriptor.fetchLimit = Self.recentMessageWindow
        let recentMessages = (try? modelContext.fetch(recentDescriptor)) ?? []
        var unreadDescriptor = UnreadCounter.visibleIncoming(profileID: profileID)
        unreadDescriptor.sortBy = recentDescriptor.sortBy
        let unreadMessages = (try? modelContext.fetch(unreadDescriptor)) ?? []
        let channels = (try? modelContext.fetch(FetchDescriptor<PersistedChannel>(
            predicate: #Predicate<PersistedChannel> { $0.deviceProfileID == profileID }
        ))) ?? []
        let contacts = (try? modelContext.fetch(FetchDescriptor<PersistedContact>(
            predicate: #Predicate<PersistedContact> { $0.deviceProfileID == profileID }
        ))) ?? []
        // Not uniqueKeys: a duplicate row (the case ContactSyncService
        // self-heals, but only on its next sync) would trap here every 15 s.
        let contactsByKey = Dictionary(contacts.map { ($0.publicKeyHex, $0) }, uniquingKeysWith: { a, b in
            a.lastModified >= b.lastModified ? a : b
        })

        struct Stats { var lastMessage: PersistedMessage?; var unreadCount = 0; var hasMention = false }
        var statsByThread: [String: Stats] = [:]
        for message in recentMessages where message.kind != .room {
            let threadID = message.threadID
            var stats = statsByThread[threadID] ?? Stats()
            if stats.lastMessage == nil { stats.lastMessage = message }
            statsByThread[threadID] = stats
        }
        for message in unreadMessages where message.kind != .room {
            let threadID = message.threadID
            var stats = statsByThread[threadID] ?? Stats()
            // Both fetches are newest-first, so if the recent slice missed
            // this thread entirely the newest unread message is the best
            // "last message" we have for it.
            if stats.lastMessage == nil { stats.lastMessage = message }
            stats.unreadCount += 1
            if message.isMention { stats.hasMention = true }
            statsByThread[threadID] = stats
        }

        var summaries: [WatchChatSummary] = []
        for channel in channels {
            let threadID = "channel:\(channel.index)"
            let stats = statsByThread[threadID] ?? Stats()
            summaries.append(WatchChatSummary(
                threadKey: "\(profileID)|\(threadID)",
                title: channel.name,
                lastMessagePreview: stats.lastMessage?.text,
                unreadCount: stats.unreadCount,
                updatedAt: stats.lastMessage?.receivedAt ?? .distantPast,
                notificationLevel: channel.notificationLevel.rawValue,
                hasUnreadMention: stats.hasMention,
                isChannel: true
            ))
        }
        for (threadID, stats) in statsByThread where threadID.hasPrefix("direct:") {
            let peerHex = String(threadID.dropFirst("direct:".count))
            summaries.append(WatchChatSummary(
                threadKey: "\(profileID)|\(threadID)",
                title: contactsByKey[peerHex]?.advertisedName ?? String(peerHex.prefix(8)),
                lastMessagePreview: stats.lastMessage?.text,
                unreadCount: stats.unreadCount,
                updatedAt: stats.lastMessage?.receivedAt ?? .distantPast,
                hasUnreadMention: stats.hasMention,
                isChannel: false
            ))
        }
        // Most recently active first, capped so the Watch's tiny screen and
        // WatchConnectivity's own message-size limits both stay comfortable.
        return summaries.sorted { $0.updatedAt > $1.updatedAt }.prefix(20).map { $0 }
    }

    /// How many of the newest messages `currentChatSummaries` scans for
    /// per-thread previews. The Watch list itself is capped at 20 threads.
    private static let recentMessageWindow = 400

    private func recentMessages(threadKey: String, limit: Int = 30) -> [WatchMessage] {
        guard let modelContext, let (profileID, threadID) = Self.parse(threadKey: threadKey) else { return [] }
        let descriptor: FetchDescriptor<PersistedMessage>
        switch Self.target(for: threadID) {
        case let .direct(peerHex):
            descriptor = FetchDescriptor<PersistedMessage>(
                predicate: #Predicate<PersistedMessage> {
                    $0.deviceProfileID == profileID && $0.isDeletedLocally == false && !$0.isKeywordFiltered
                        && $0.peerPublicKeyHex == peerHex && $0.kindRawValue == "direct"
                },
                sortBy: [SortDescriptor(\.receivedAt, order: .reverse), SortDescriptor(\.id)]
            )
        case let .channel(index):
            descriptor = FetchDescriptor<PersistedMessage>(
                predicate: #Predicate<PersistedMessage> {
                    $0.deviceProfileID == profileID && $0.isDeletedLocally == false && !$0.isKeywordFiltered
                        && $0.channelIndex == index && $0.kindRawValue == "channel"
                },
                sortBy: [SortDescriptor(\.receivedAt, order: .reverse), SortDescriptor(\.id)]
            )
        case .unknown:
            return []
        }
        var limited = descriptor
        limited.fetchLimit = limit
        let messages = (try? modelContext.fetch(limited)) ?? []
        return messages.reversed().map(Self.watchMessage)
    }

    /// The watch's view of one message: channel text split into sender and
    /// body, the delivery state collapsed to what a wrist needs, and the
    /// hop count when the message came in over a flood path.
    static func watchMessage(_ message: PersistedMessage) -> WatchMessage {
        var text = message.text
        var sender: String?
        if message.kind == .channel, !message.isOutgoing, let split = ChannelTextPrefix.split(message.text) {
            sender = split.sender
            text = split.body
        }
        return WatchMessage(
            id: message.id.uuidString,
            text: text,
            isOutgoing: message.isOutgoing,
            timestamp: message.senderTimestamp,
            senderName: sender,
            delivery: message.isOutgoing ? deliveryState(message) : nil,
            hopCount: message.isOutgoing ? nil : message.pathLength.flatMap { decodePathLen($0)?.hopCount }
        )
    }

    static func deliveryState(_ message: PersistedMessage) -> WatchDeliveryState {
        switch message.deliveryStatus {
        case .sending: .sending
        case .acknowledged: .delivered
        case .failed: .failed
        case .sent, .notApplicable: message.heardRepeats > 0 ? .heard : .sent
        }
    }

    /// The connected node's most recently heard contacts, repeaters and
    /// rooms, for the watch's node list and compass.
    private func nodeList(limit: Int = 100) -> WatchNodeList {
        guard let hub, let modelContext,
              let connection = hub.connections.first(where: { $0.state == .connected })
        else { return WatchNodeList(nodes: [], ownLatitude: nil, ownLongitude: nil) }
        let profileID = connection.profileID
        var descriptor = FetchDescriptor<PersistedContact>(
            predicate: #Predicate<PersistedContact> { $0.deviceProfileID == profileID },
            sortBy: [SortDescriptor(\.lastAdvertisement, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        let contacts = (try? modelContext.fetch(descriptor)) ?? []
        let nodes = contacts.map { contact -> WatchNode in
            let kind: WatchNode.Kind = switch contact.typeRawValue {
            case 0x02: .repeater
            case 0x03: .room
            case 0x04: .sensor
            default: .chat
            }
            // MeshCore uses 0, 0 for "no position advertised".
            let hasPosition = contact.latitude != 0 || contact.longitude != 0
            return WatchNode(
                publicKeyHex: contact.publicKeyHex,
                name: contact.advertisedName,
                kind: kind,
                latitude: hasPosition ? contact.latitude : nil,
                longitude: hasPosition ? contact.longitude : nil,
                lastHeard: contact.lastAdvertisement,
                isFavorite: contact.isFavorite,
                threadKey: kind == .chat ? "\(profileID)|direct:\(contact.publicKeyHex)" : nil
            )
        }
        let own = connection.selfInfo
        let ownHasPosition = own.map { $0.latitude != 0 || $0.longitude != 0 } ?? false
        return WatchNodeList(
            nodes: nodes,
            ownLatitude: ownHasPosition ? own?.latitude : nil,
            ownLongitude: ownHasPosition ? own?.longitude : nil
        )
    }

    private func sendMessage(threadKey: String, text: String) async -> Bool {
        guard let (profileID, threadID) = Self.parse(threadKey: threadKey) else { return false }
        switch Self.target(for: threadID) {
        case let .direct(peerHex):
            return await DeviceHub.sendForegroundDirectMessage(text: text, toPublicKeyHex: peerHex, onlyIfActiveProfileIs: profileID)
        case let .channel(index):
            return await DeviceHub.sendForegroundChannelMessage(text: text, channelIndex: index, onlyIfActiveProfileIs: profileID)
        case .unknown:
            return false
        }
    }

    enum ParsedTarget: Equatable {
        case direct(String)
        case channel(UInt8)
        case unknown
    }

    nonisolated static func target(for threadID: String) -> ParsedTarget {
        if threadID.hasPrefix("direct:") {
            return .direct(String(threadID.dropFirst("direct:".count)))
        }
        if threadID.hasPrefix("channel:"), let index = UInt8(threadID.dropFirst("channel:".count)) {
            return .channel(index)
        }
        return .unknown
    }

    nonisolated static func parse(threadKey: String) -> (profileID: String, threadID: String)? {
        guard let separatorRange = threadKey.range(of: "|") else { return nil }
        let profileID = String(threadKey[threadKey.startIndex..<separatorRange.lowerBound])
        let threadID = String(threadKey[separatorRange.upperBound...])
        return (profileID, threadID)
    }
}

extension WatchConnectivityService: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.updatePushLoop() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.updatePushLoop() }
    }

    /// Messages the watch queued while the phone was out of range
    /// (`transferUserInfo`), delivered once it's back.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard userInfo[WatchRequestKey.type] as? String == WatchRequestType.sendMessage,
              let threadKey = userInfo[WatchRequestKey.threadKey] as? String,
              let text = userInfo[WatchRequestKey.text] as? String
        else { return }
        Task { @MainActor in
            // Older watches may already have queued a report before updating.
            guard MECPReport.canQueueFromWatch(text) else {
                NotificationManager.shared.postWatchMessageNotSent(text: text)
                return
            }
            let sent = await self.sendMessage(threadKey: threadKey, text: text)
            if !sent { NotificationManager.shared.postWatchMessageNotSent(text: text) }
            self.pushCurrentContext()
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor in self.updatePushLoop() }
    }
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        // Neither `[String: Any]` nor a plain closure over it is Sendable,
        // so crossing into the @MainActor Task below needs an explicit
        // opt-out box — this delegate callback itself guarantees no
        // concurrent access to either value from here on.
        let box = IncomingRequestBox(message: message, replyHandler: replyHandler)
        Task { @MainActor in
            guard let type = box.message[WatchRequestKey.type] as? String else {
                box.reply([:])
                return
            }
            if type == WatchRequestType.fetchNodes {
                let encoded = (try? JSONEncoder().encode(self.nodeList())) ?? Data()
                box.reply([WatchRequestKey.nodes: encoded])
                return
            }
            if type == WatchRequestType.retry {
                let id = (box.message[WatchRequestKey.messageID] as? String).flatMap(UUID.init(uuidString:))
                let ok: Bool
                if let id { ok = await self.hub?.retryMessage(id: id) ?? false }
                else { ok = false }
                box.reply([WatchRequestKey.ok: ok])
                return
            }
            guard let threadKey = box.message[WatchRequestKey.threadKey] as? String else {
                box.reply([:])
                return
            }
            switch type {
            case WatchRequestType.fetchMessages:
                let messages = self.recentMessages(threadKey: threadKey)
                let encoded = (try? JSONEncoder().encode(messages)) ?? Data()
                box.reply([WatchRequestKey.messages: encoded])
            case WatchRequestType.sendMessage:
                guard let text = box.message[WatchRequestKey.text] as? String else {
                    box.reply([WatchRequestKey.sent: false])
                    return
                }
                let sent = await self.sendMessage(threadKey: threadKey, text: text)
                box.reply([WatchRequestKey.sent: sent])
                self.pushCurrentContext()
            case WatchRequestType.markRead:
                var ok = false
                if let (profileID, threadID) = Self.parse(threadKey: threadKey) {
                    ok = self.hub?.markThreadRead(profileID: profileID, threadID: threadID) ?? false
                }
                box.reply([WatchRequestKey.ok: ok])
                if ok { self.pushCurrentContext() }
            default:
                box.reply([:])
            }
        }
    }
}

/// See the doc comment at its one call site above.
private final class IncomingRequestBox: @unchecked Sendable {
    let message: [String: Any]
    private let replyHandler: ([String: Any]) -> Void

    init(message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        self.message = message
        self.replyHandler = replyHandler
    }

    func reply(_ payload: [String: Any]) {
        replyHandler(payload)
    }
}
#endif
