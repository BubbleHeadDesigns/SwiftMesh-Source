//
//  MeshShortcutsIntents.swift
//  SwiftMesh
//
//  Shortcuts actions added in 1.0.1: read recent messages, share your
//  location, connect or disconnect a radio, and open a conversation, plus
//  the conversation and radio entities they use. The 1.0 send actions live
//  in MeshLogAnalysisIntent.swift.
//
//  A radio session belongs to the running app (Bluetooth can't be handed
//  to Shortcuts), so anything that talks to the mesh needs SwiftMesh
//  running with a connected radio. When it isn't, these ask to open
//  SwiftMesh, wait for the radio to connect, and then carry on.
//

#if canImport(AppIntents)
import AppIntents
import CoreLocation
import MeshCore

// MARK: - Conversation (a channel or a contact)

/// A channel or contact on one of your radios, for actions that work with
/// either. The id embeds the device profile, so a shortcut keeps pointing
/// at the same conversation on the same radio.
struct MeshConversationEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mesh Conversation"
    static let defaultQuery = MeshConversationEntityQuery()

    /// "channel|<profileID>|<index>" or "contact|<profileID>|<publicKeyHex>".
    let id: String
    @Property(title: "Name") var name: String
    @Property(title: "Is Channel") var isChannel: Bool
    let profileID: String
    let deviceDisplayName: String
    let channelIndex: UInt8?
    let publicKeyHex: String?
    let contactTypeRawValue: UInt8?

    init(channel entry: MeshChannelDirectoryEntry) {
        id = "channel|\(entry.profileID)|\(entry.index)"
        profileID = entry.profileID
        deviceDisplayName = entry.deviceDisplayName
        channelIndex = entry.index
        publicKeyHex = nil
        contactTypeRawValue = nil
        name = entry.name
        isChannel = true
    }

    init(contact entry: MeshContactDirectoryEntry) {
        id = "contact|\(entry.profileID)|\(entry.publicKeyHex)"
        profileID = entry.profileID
        deviceDisplayName = entry.deviceDisplayName
        channelIndex = nil
        publicKeyHex = entry.publicKeyHex
        contactTypeRawValue = entry.typeRawValue
        name = entry.name
        isChannel = false
    }

    /// PersistedMessage.threadID for this conversation.
    var threadID: String {
        if let channelIndex { return "channel:\(channelIndex)" }
        let isRoom = contactTypeRawValue.flatMap(ContactType.init(rawValue:)) == .room
        return "\(isRoom ? "room" : "direct"):\(publicKeyHex ?? "unknown")"
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: "\(isChannel ? String(localized: "Channel") : String(localized: "Contact")) · \(deviceDisplayName)",
            image: .init(systemName: isChannel ? "number" : "person.fill")
        )
    }
}

struct MeshConversationEntityQuery: EntityStringQuery {
    private func all() -> [MeshConversationEntity] {
        MeshDirectoryStore.loadChannels().map(MeshConversationEntity.init(channel:))
            + MeshDirectoryStore.loadContacts().map(MeshConversationEntity.init(contact:))
    }

    func entities(for identifiers: [MeshConversationEntity.ID]) async throws -> [MeshConversationEntity] {
        let ids = Set(identifiers)
        return all().filter { ids.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [MeshConversationEntity] {
        // Spoken and typed channel names often leave off the "#".
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#")).lowercased()
        guard !needle.isEmpty else { return [] }
        return all().filter { $0.name.lowercased().contains(needle) }
    }

    func suggestedEntities() async throws -> [MeshConversationEntity] {
        Array(all().prefix(50))
    }
}

// MARK: - Radio (a saved device)

struct MeshRadioEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mesh Radio"
    static let defaultQuery = MeshRadioEntityQuery()

    /// The device profile ID.
    let id: String
    @Property(title: "Name") var name: String

    init(snapshot: DeviceWidgetSnapshot) {
        id = snapshot.profileID
        name = snapshot.displayName
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", image: .init(systemName: "antenna.radiowaves.left.and.right"))
    }
}

struct MeshRadioEntityQuery: EntityStringQuery {
    func entities(for identifiers: [MeshRadioEntity.ID]) async throws -> [MeshRadioEntity] {
        let ids = Set(identifiers)
        return LiveStatusSnapshots.current().filter { ids.contains($0.profileID) }.map(MeshRadioEntity.init(snapshot:))
    }

    func entities(matching string: String) async throws -> [MeshRadioEntity] {
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        return LiveStatusSnapshots.current()
            .filter { $0.displayName.lowercased().contains(needle) }
            .map(MeshRadioEntity.init(snapshot:))
    }

    func suggestedEntities() async throws -> [MeshRadioEntity] {
        LiveStatusSnapshots.current().map(MeshRadioEntity.init(snapshot:))
    }
}

// MARK: - Message (an action's output)

/// One message, as handed to the next action in a shortcut.
struct MeshMessageEntity: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mesh Message"

    @Property(title: "Text") var text: String
    @Property(title: "Sender") var sender: String
    @Property(title: "Date") var date: Date
    @Property(title: "Is From Me") var isFromMe: Bool
    @Property(title: "Conversation") var conversation: String

    init() {
        text = ""
        sender = ""
        date = .now
        isFromMe = false
        conversation = ""
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(sender): \(text)", subtitle: "\(date.formatted(date: .abbreviated, time: .shortened))")
    }
}

// MARK: - Shared plumbing

enum MeshShortcutSupport {
    /// Long enough for the app to open and Bluetooth to reconnect.
    static let connectTimeout: Duration = .seconds(25)

    /// Asks to open SwiftMesh when it doesn't have a connected radio, then
    /// waits for one. False if there's still no radio after that.
    static func ensureConnected<I: ForegroundContinuableIntent>(
        _ intent: I,
        profileID: String?,
        reason: LocalizedStringResource
    ) async throws -> Bool {
        if try await DeviceHub.waitForConnection(profileID: profileID, timeout: .seconds(2)) { return true }
        // Not running: open the app, which reconnects the last radio on
        // launch. Running without the radio (Bluetooth dropped while in
        // the background, or a different radio wanted): ask it to connect.
        if await MainActor.run(body: { DeviceHub.shared == nil }) {
            try await intent.requestToContinueInForeground(IntentDialog(reason))
            _ = try await DeviceHub.waitForHub(timeout: .seconds(10))
        }
        try Task.checkCancellation()
        await MainActor.run { DeviceHub.reconnectForShortcut(profileID: profileID) }
        return try await DeviceHub.waitForConnection(profileID: profileID, timeout: connectTimeout)
    }

    static func send(_ text: String, to conversation: MeshConversationEntity) async -> Bool {
        if let index = conversation.channelIndex {
            return await DeviceHub.sendForegroundChannelMessage(
                text: text, channelIndex: index, onlyIfActiveProfileIs: conversation.profileID
            )
        }
        guard let key = conversation.publicKeyHex else { return false }
        return await DeviceHub.sendForegroundDirectMessage(
            text: text, toPublicKeyHex: key, onlyIfActiveProfileIs: conversation.profileID
        )
    }

    /// One fresh location fix from this device, or nil within `timeout`.
    @MainActor
    static func currentLocation(timeout: Duration = .seconds(12)) async throws -> CLLocationCoordinate2D? {
        try Task.checkCancellation()
        let location = LocationManager.shared
        if location.authorizationStatus == .notDetermined { location.requestAuthorization() }
        let reason = "shortcut-share-location"
        let startedAt = Date.now
        location.startUpdating(reason: reason)
        defer { location.stopUpdating(reason: reason) }
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if let coordinate = location.currentLocation,
               let fixAt = location.currentFixTimestamp,
               fixAt >= startedAt.addingTimeInterval(-60) {
                return coordinate
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }
}

// MARK: - Get Recent Messages

struct GetRecentMeshMessagesIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Get Recent Mesh Messages"
    static let description = IntentDescription("Gets the latest messages in a SwiftMesh channel or conversation, newest first.")

    @Parameter(title: "Conversation") var conversation: MeshConversationEntity
    @Parameter(title: "Count", default: 5, inclusiveRange: (1, 50)) var count: Int
    @Parameter(title: "Unread Only", default: false) var unreadOnly: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Get the last \(\.$count) messages in \(\.$conversation)") {
            \.$unreadOnly
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[MeshMessageEntity]> & ProvidesDialog {
        // Reading needs the app's store, not the radio.
        if await MainActor.run(body: { DeviceHub.shared == nil }) {
            try await requestToContinueInForeground("Open SwiftMesh to read your messages.")
            _ = try await DeviceHub.waitForHub(timeout: .seconds(10))
        }
        let conversation = conversation
        let messages: [MeshMessageEntity]? = await MainActor.run {
            guard let stored = DeviceHub.recentMessages(
                profileID: conversation.profileID, threadID: conversation.threadID,
                limit: count, unreadOnly: unreadOnly
            ) else { return nil }
            return stored.map { message in
                let entity = MeshMessageEntity()
                // Channel text arrives as "Name: message".
                let split = conversation.isChannel ? ChannelTextPrefix.split(message.text) : nil
                entity.text = split.map { String($0.body).trimmingCharacters(in: .whitespaces) } ?? message.text
                entity.sender = message.isOutgoing
                    ? String(localized: "Me")
                    : (split.map { String($0.sender) } ?? conversation.name)
                entity.date = message.isOutgoing ? message.senderTimestamp : message.receivedAt
                entity.isFromMe = message.isOutgoing
                entity.conversation = conversation.name
                return entity
            }
        }
        guard let messages else {
            return .result(value: [], dialog: "SwiftMesh isn't ready yet. Open it and try again.")
        }
        if messages.isEmpty {
            return .result(value: [], dialog: unreadOnly ? "No unread messages in \(conversation.name)." : "No messages in \(conversation.name) yet.")
        }
        return .result(value: messages, dialog: "^[\(messages.count) message](inflect: true) from \(conversation.name).")
    }
}

// MARK: - Share My Location

struct ShareMeshLocationIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Share My Location on the Mesh"
    static let description = IntentDescription("Sends this device's current location to a SwiftMesh channel or contact.")

    @Parameter(title: "Conversation") var conversation: MeshConversationEntity
    @Parameter(title: "Confirm Before Sending", default: true) var confirmBeforeSending: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Share my location with \(\.$conversation)") {
            \.$confirmBeforeSending
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        guard try await MeshShortcutSupport.ensureConnected(
            self, profileID: conversation.profileID,
            reason: "Open SwiftMesh to reach your radio."
        ) else {
            return .result(value: false, dialog: "SwiftMesh couldn't reach the radio for \(conversation.name).")
        }
        guard let fix = try await MeshShortcutSupport.currentLocation() else {
            return .result(value: false, dialog: "Couldn't get your location. Check that SwiftMesh can use Location Services.")
        }
        let text = WatchCompass.locationMessage(latitude: fix.latitude, longitude: fix.longitude)
        if confirmBeforeSending {
            // A cancel throws and ends the shortcut before anything is sent.
            try await requestConfirmation(
                actionName: .send,
                dialog: conversation.isChannel
                    ? IntentDialog("Send your exact location to everyone on \(conversation.name)?")
                    : IntentDialog("Send your exact location to \(conversation.name)?")
            )
        }
        let sent = await MeshShortcutSupport.send(text, to: conversation)
        return .result(
            value: sent,
            dialog: sent ? "Sent your location to \(conversation.name)." : "Couldn't send to \(conversation.name)."
        )
    }
}

// MARK: - Connect / Disconnect

struct ConnectMeshRadioIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Connect Mesh Radio"
    static let description = IntentDescription("Connects SwiftMesh to one of your saved radios and waits until it's connected.")

    @Parameter(title: "Radio") var radio: MeshRadioEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Connect to \(\.$radio)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        if await MainActor.run(body: { DeviceHub.shared == nil }) {
            try await requestToContinueInForeground("Open SwiftMesh to connect your radio.")
        }
        guard try await DeviceHub.waitForHub(timeout: .seconds(10)) else {
            return .result(value: false, dialog: "SwiftMesh isn't ready yet. Open it and try again.")
        }
        let profileID = radio.id
        guard await MainActor.run(body: { DeviceHub.connectSavedDevice(profileID: profileID) }) else {
            return .result(value: false, dialog: "\(radio.name) isn't saved in SwiftMesh on this device.")
        }
        let connected = try await DeviceHub.waitForConnection(profileID: profileID, timeout: MeshShortcutSupport.connectTimeout)
        return .result(
            value: connected,
            dialog: connected ? "Connected to \(radio.name)." : "Couldn't connect to \(radio.name). Check that it's on and in range."
        )
    }
}

struct DisconnectMeshRadioIntent: AppIntent {
    static let title: LocalizedStringResource = "Disconnect Mesh Radio"
    static let description = IntentDescription("Disconnects SwiftMesh from one of your radios.")

    @Parameter(title: "Radio") var radio: MeshRadioEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Disconnect from \(\.$radio)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let profileID = radio.id
        let done = await DeviceHub.disconnectSavedDevice(profileID: profileID)
        return .result(value: done, dialog: done ? "Disconnected from \(radio.name)." : "\(radio.name) wasn't connected.")
    }
}

// MARK: - Open Conversation

struct OpenMeshConversationIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Mesh Conversation"
    static let description = IntentDescription("Opens a channel or conversation in SwiftMesh.")

    @Parameter(title: "Conversation") var target: MeshConversationEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        let info = MessageNotificationInfo(
            deviceProfileID: target.profileID,
            threadID: target.threadID,
            peerPublicKeyHex: target.publicKeyHex,
            channelIndex: target.channelIndex
        )
        // On a cold launch the window and its listeners come up after the
        // app does; wait for the hub (created with the window), then post.
        _ = try await DeviceHub.waitForHub(timeout: .seconds(10))
        try await Task.sleep(for: .milliseconds(400))
        NotificationCenter.default.post(name: .swiftMeshOpenThread, object: info)
        return .result()
    }
}
#endif
