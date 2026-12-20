//  RepeaterAdminService.swift
//  SwiftMesh
//
//  Login, CLI commands, telemetry/stats, and neighbours for a repeater or
//  room-server contact (Phase 5). Most of this maps directly onto real,
//  documented package APIs (login, requestStatus, requestTelemetry,
//  requestNeighbours). Two features — "set radio params remotely" and
//  "remote reboot" — have no dedicated binary op in the vendored package;
//  the package's own docs point at the same admin CLI every other MeshCore
//  client uses (`sendCommand`), so those two go through free-text CLI
//  commands (`set radio ...`, `set tx ...`, `reboot`) following the
//  convention documented for meshcore-cli and mc-webui. That convention has
//  not been checked against real firmware from here — verify the exact
//  command grammar against a real repeater before relying on it.

import Foundation
import Security
import MeshCore

@MainActor
@Observable
final class RepeaterAdminService {
    enum RoomAccess: String {
        case guest = "Guest"
        case readOnly = "Read only"
        case participant = "Participant"
        case administrator = "Administrator"

        var canPost: Bool {
            self == .participant || self == .administrator
        }
    }

    struct CommandLogEntry: Identifiable {
        let id = UUID()
        let sentAt = Date()
        let text: String
        let isOutgoing: Bool
    }

    struct LiveLogEntry: Identifiable {
        let id = UUID()
        let sentAt: Date
        let level: String
        let text: String
        let sourcePublicKeyPrefix: String

        init(level: String, text: String, sourcePublicKeyPrefix: String, sentAt: Date = Date()) {
            self.sentAt = sentAt
            self.level = level
            self.text = text
            self.sourcePublicKeyPrefix = sourcePublicKeyPrefix
        }
    }

    private static let liveLogCapacity = 250
    private static let persistedLiveLogCapacity = 1000
    private(set) var isLoggedIn = false
    private(set) var roomAccess: RoomAccess?
    private(set) var roomPublicKeyHex: String?
    private(set) var lastStatus: StatusResponse?
    private(set) var lastTelemetry: TelemetryResponse?
    private(set) var lastNeighbours: [Neighbour] = []
    private(set) var lastACL: [ACLEntry] = []
    private(set) var lastMMA: [MMAEntry] = []
    private(set) var lastOwnerInfo: OwnerInfoResponse?
    /// The repeater's own `clock` reply, read back after a sync.
    private(set) var lastClockReply: String?
    /// Region names from the binary regions request (flood-allowed regions;
    /// a `$` prefix marks a private one). Nil until first read.
    private(set) var lastRegions: [String]?
    private(set) var isWorkingOnRegions = false
    private(set) var lastLinkCheck: LinkCheckResult?
    private(set) var isCheckingLink = false

    /// Outcome of `checkLink`: status requests sent and answered, average
    /// round trip, and the RSSI the repeater reported for its last received
    /// packet — normally our request, so it's how well it hears us.
    struct LinkCheckResult: Equatable {
        let attempts: Int
        let replies: Int
        let averageRoundTrip: TimeInterval?
        let repeaterHeardRSSI: Int?
        let repeaterNoiseFloor: Int?
        let checkedAt: Date
    }
    private(set) var commandLog: [CommandLogEntry] = []
    private(set) var liveLog: [LiveLogEntry] = []
    private(set) var isLoadingSettings: Bool = false
    private(set) var lastQueriedRadioSettings = QueriedRadioSettings()
    private(set) var lastError: String?
    private(set) var lastReplySummary: String?
    /// The node the per-node state above (login, status, ACL, console...)
    /// belongs to. There's one admin service per companion but many
    /// repeaters/rooms, so without this, logging into A and then opening B
    /// showed B as "Logged in" with A's ACL, status and console, and B's
    /// Apply/Reboot buttons live. See `prepare(for:)` and `isLoggedIn(to:)`.
    private(set) var adminContactHex: String?
    /// True only when the node explicitly rejected the last login (wrong
    /// password), as opposed to a timeout or send error. Only a rejection
    /// should forget a saved password: one dropped LoRa packet used to.
    private(set) var lastLoginWasRejected = false

    /// Logged in to *this* node, not merely to some node.
    func isLoggedIn(to contact: PersistedContact) -> Bool {
        isLoggedIn && adminContactHex == contact.publicKeyHex
    }

    /// Called when an admin screen opens. Switching to a different node
    /// clears every piece of per-node state and stops the previous node's
    /// listeners, so its replies can't land in the new node's console.
    func prepare(for contact: PersistedContact) {
        guard adminContactHex != contact.publicKeyHex else { return }
        replyTask?.cancel()
        liveLogTask?.cancel()
        keepAliveTask?.cancel()
        replyTask = nil
        liveLogTask = nil
        keepAliveTask = nil
        liveLogKeyPrefix = nil
        isLoggedIn = false
        lastStatus = nil
        lastTelemetry = nil
        lastNeighbours = []
        lastACL = []
        lastMMA = []
        lastOwnerInfo = nil
        lastClockReply = nil
        lastRegions = nil
        lastLinkCheck = nil
        commandLog = []
        lastError = nil
        lastReplySummary = nil
        lastReplyTimestamp = nil
        lastReplyText = nil
        lastQueriedRadioSettings = QueriedRadioSettings()
        pendingRadioQueries = []
        adminContactHex = contact.publicKeyHex
    }

    weak var routeConnection: DeviceConnection?
    private var session: MeshCoreSession?
    private var replyTask: Task<Void, Never>?
    private var liveLogTask: Task<Void, Never>?
    private var liveLogKeyPrefix: Data?
    private var loadedLogSources: Set<String> = []
    private var liveLogStores: [String: PersistentLogStore] = [:]
    private var keepAliveTask: Task<Void, Never>?
    private(set) var lastReplyTimestamp: Date?
    private(set) var lastReplyText: String?
    private var pendingRadioQueries: [RadioSettingQuery] = []
    /// Injected by DeviceServices so Room Server keep-alives use the durable
    /// conversation watermark without making this admin service own chat data.
    var roomSyncSince: @MainActor (Data) -> UInt32 = { _ in 0 }

    func attach(session: MeshCoreSession) {
        replyTask?.cancel()
        liveLogTask?.cancel()
        keepAliveTask?.cancel()
        replyTask = nil
        liveLogTask = nil
        keepAliveTask = nil
        liveLogKeyPrefix = nil
        self.session = session
    }

    func detach() {
        replyTask?.cancel()
        liveLogTask?.cancel()
        keepAliveTask?.cancel()
        replyTask = nil
        liveLogTask = nil
        keepAliveTask = nil
        liveLogKeyPrefix = nil
        isLoggedIn = false
        roomAccess = nil
        roomPublicKeyHex = nil
        session = nil
    }

    func login(to contact: PersistedContact, password: String, rememberPassword: Bool = false) async -> Bool {
        guard let session, let key = Data(hexString: contact.publicKeyHex) else { return false }
        prepare(for: contact)
        lastLoginWasRejected = false
        do {
            let observation = RouteObservation(routeConnection, session, contact)
            let sent = try await session.sendLogin(to: key, password: password)
            // Only this node's reply counts. "Any login result" let a late
            // success from an earlier, timed-out login to another node mark
            // this one logged in, save the wrong password to its Keychain
            // entry, and apply that node's room permissions. A success with
            // no prefix (a truncated frame) is not accepted as this node's.
            let event = await session.waitForEvent(filter: EventFilter { event in
                switch event {
                case let .loginSuccess(info):
                    return !info.publicKeyPrefix.isEmpty && key.starts(with: info.publicKeyPrefix)
                case let .loginFailed(prefix):
                    guard let prefix, !prefix.isEmpty else { return true }
                    return key.starts(with: prefix)
                default:
                    return false
                }
            }, timeout: 10)
            switch event {
            case let .loginSuccess(info):
                setRememberedPassword(password: password, for: contact, enabled: rememberPassword)
                isLoggedIn = true
                lastError = nil
                if contact.typeRawValue == ContactType.room.rawValue {
                    roomPublicKeyHex = contact.publicKeyHex
                    roomAccess = Self.roomAccess(from: info.permissions, isAdmin: info.isAdmin)
                }
                activateLogSource(for: key)
                startListening(for: key)
                startLiveLogListening(for: key)
                if contact.typeRawValue == ContactType.room.rawValue {
                    startKeepAlive(for: key)
                }
                await observation?.finish(success: true, sent: sent.route == 0 ? .direct : sent.route == 1 ? .flood : .unknown)
                return true
            case .loginFailed:
                observation?.note("Login rejected. Route history unchanged.")
                isLoggedIn = false
                lastLoginWasRejected = true
                lastError = "Login rejected."
                return false
            default:
                isLoggedIn = false
                await observation?.finish(success: false, sent: sent.route == 0 ? .direct : .unknown)
                lastError = "No response from node."
                return false
            }
        } catch {
            lastError = error.userSentence
            return false
        }
    }

    func logout(from contact: PersistedContact) async {
        guard let session, let key = Data(hexString: contact.publicKeyHex) else { return }
        try? await session.sendLogout(to: key)
        guard adminContactHex == contact.publicKeyHex else { return }
        isLoggedIn = false
        if roomPublicKeyHex == contact.publicKeyHex {
            roomAccess = nil
            roomPublicKeyHex = nil
        }
        lastACL = []
        lastMMA = []
        lastOwnerInfo = nil
        replyTask?.cancel()
        liveLogTask?.cancel()
        keepAliveTask?.cancel()
        replyTask = nil
        liveLogTask = nil
        keepAliveTask = nil
        liveLogKeyPrefix = nil
    }

    /// A known guest or read-only Room login must not be offered a composer.
    /// Before login, keep the composer available because public Room Servers
    /// may permit posting without an authenticated role.
    func canPost(toRoom contact: PersistedContact) -> Bool {
        guard roomPublicKeyHex == contact.publicKeyHex, let roomAccess else { return true }
        return roomAccess.canPost
    }

    func roomAccessLabel(for contact: PersistedContact) -> String? {
        guard roomPublicKeyHex == contact.publicKeyHex else { return nil }
        return roomAccess?.rawValue
    }

    /// The active admin node's responses belong to its console/live log.
    /// Keeping this test here prevents the chat layer from guessing based on
    /// message wording or contact type.
    func handlesAdminResponse(from senderPublicKeyPrefix: Data) -> Bool {
        guard isLoggedIn, let liveLogKeyPrefix else { return false }
        return senderPublicKeyPrefix.starts(with: liveLogKeyPrefix)
    }

    private static func roomAccess(from permissions: UInt8, isAdmin: Bool) -> RoomAccess {
        if isAdmin || permissions >= 3 { return .administrator }
        switch permissions {
        case 2: return RoomAccess.participant
        case 1: return RoomAccess.readOnly
        default: return RoomAccess.guest
        }
    }

    func sendCommand(_ text: String, to contact: PersistedContact) async {
        guard let session, let key = Data(hexString: contact.publicKeyHex) else { return }
        commandLog.append(CommandLogEntry(text: LocalNodeCLIService.redactedForLog(text), isOutgoing: true))
        do {
            _ = try await session.sendCommand(to: key, command: text)
        } catch {
            lastError = error.userSentence
        }
    }

    func requestStatus(from contact: PersistedContact, type: ContactType) async {
        guard let session, let key = Data(hexString: contact.publicKeyHex) else { return }
        activateLogSource(for: key)
        ensureLiveLogListening(for: key)
        do {
            lastStatus = try await RouteObservation.query(routeConnection, session, contact) {
                try await session.requestStatus(from: key, type: type, evidence: $0)
            }
            lastError = nil
            addLiveLog(level: "status", text: "requested status for \(contact.advertisedName)", sourcePublicKeyPrefix: key.prefix(6).hexString)
        } catch {
            lastError = error.userSentence
            addLiveLog(level: "status", text: "status request failed: \(error.userMessage)", sourcePublicKeyPrefix: key.prefix(6).hexString)
        }
    }

    func requestTelemetry(from contact: PersistedContact) async {
        guard let session, let key = Data(hexString: contact.publicKeyHex) else { return }
        activateLogSource(for: key)
        ensureLiveLogListening(for: key)
        do {
            lastTelemetry = try await RouteObservation.query(routeConnection, session, contact) {
                try await session.requestTelemetry(from: key, evidence: $0)
            }
            lastError = nil
            addLiveLog(level: "telemetry", text: "requested telemetry for \(contact.advertisedName)", sourcePublicKeyPrefix: key.prefix(6).hexString)
        } catch {
            lastError = error.userSentence
            addLiveLog(level: "telemetry", text: "telemetry request failed: \(error.userMessage)", sourcePublicKeyPrefix: key.prefix(6).hexString)
        }
    }

    func requestNeighbours(from contact: PersistedContact) async {
        guard let session, let key = Data(hexString: contact.publicKeyHex) else { return }
        ensureLiveLogListening(for: key)
        do {
            let response = try await session.fetchAllNeighbours(from: key, orderBy: 0, pubkeyPrefixLength: 6)
            lastNeighbours = response.neighbours
            lastError = nil
        } catch {
            lastError = error.userSentence
        }
    }

    /// Access-control list and min/max/avg sensor stats — both admin-only
    /// binary requests, so they need an authenticated session first.
    func requestACL(from contact: PersistedContact) async {
        guard let session, let key = Data(hexString: contact.publicKeyHex) else { return }
        do {
            lastACL = try await session.requestACL(from: key).entries
            lastError = nil
        } catch {
            lastError = error.userSentence
        }
    }

    func requestMMA(from contact: PersistedContact, start: Date, end: Date) async {
        guard let session, let key = Data(hexString: contact.publicKeyHex) else { return }
        do {
            lastMMA = try await session.requestMMA(from: key, start: start, end: end).data
            lastError = nil
        } catch {
            lastError = error.userSentence
        }
    }

    func requestOwnerInfo(from contact: PersistedContact) async {
        guard let session, let key = Data(hexString: contact.publicKeyHex) else { return }
        ensureLiveLogListening(for: key)
        do {
            lastOwnerInfo = try await session.requestOwnerInfo(from: key)
            lastError = nil
        } catch {
            lastError = error.userSentence
        }
    }

    /// For the v1.19 settings screens (RepeaterNodeSettings, NodeGPSControls):
    /// a CLI command's reply, or nil when not logged in or no reply came.
    func runSettingCommand(_ command: String, on contact: PersistedContact) async -> String? {
        guard isLoggedIn(to: contact) else { return nil }
        // Reading a password returns it in clear; keep it out of the
        // console, reply history and the persisted live log.
        if command.hasPrefix("get ro.password") || command.hasPrefix("get guest.password") {
            redactNextReply = true
        }
        defer { redactNextReply = false }
        return await commandReply(command, to: contact)
    }

    private var redactNextReply = false
    private static let redactedReply = "> ••••••"

    /// Sends a CLI command and returns the repeater's text reply, or nil if
    /// none arrived within the reply window (~2 s).
    private func commandReply(_ command: String, to contact: PersistedContact) async -> String? {
        let start = Date()
        await sendCommand(command, to: contact)
        guard await waitForReplySnapshot(since: start) != nil else { return nil }
        return lastReplyText
    }

    /// Sets the repeater's clock from this phone, then reads it back.
    /// `time <epoch>` is the firmware's set-clock command (CommonCLI.cpp);
    /// it refuses to move a clock backwards ("(ERR: clock cannot go
    /// backwards)" — note the parentheses), which is shown as-is. `clock sync` is the fallback: it uses the companion node's
    /// timestamp on the command packet rather than the phone's.
    func syncClock(of contact: PersistedContact) async {
        guard isLoggedIn(to: contact) else {
            lastError = "Log in before setting the clock."
            return
        }
        lastError = nil
        let epoch = Int(Date().timeIntervalSince1970)
        var reply = await commandReply("time \(epoch)", to: contact)
        if reply == nil || reply?.localizedCaseInsensitiveContains("unknown") == true {
            reply = await commandReply("clock sync", to: contact)
        }
        if let reply, Self.isErrorReply(reply) {
            lastError = reply
        } else if reply == nil {
            lastError = "The repeater didn't reply to the clock command."
        }
        try? await Task.sleep(for: .milliseconds(150))
        lastClockReply = await commandReply("clock", to: contact) ?? "No reply to clock"
    }

    /// Sends `attempts` status requests (anonymous, no login) one after
    /// another and summarizes them. Each is a full mesh round trip.
    func checkLink(to contact: PersistedContact, type: ContactType, attempts: Int = 3) async {
        guard let session, let key = Data(hexString: contact.publicKeyHex) else { return }
        isCheckingLink = true
        defer { isCheckingLink = false }
        var roundTrips: [TimeInterval] = []
        var lastReply: StatusResponse?
        for attempt in 0..<attempts {
            let start = Date()
            if let reply = try? await RouteObservation.query(routeConnection, session, contact, perform: {
                try await session.requestStatus(from: key, type: type, evidence: $0)
            }) {
                roundTrips.append(Date().timeIntervalSince(start))
                lastReply = reply
                lastStatus = reply
            }
            if attempt < attempts - 1 { try? await Task.sleep(for: .milliseconds(500)) }
        }
        lastLinkCheck = Self.summarizeLinkCheck(attempts: attempts, roundTrips: roundTrips, lastReply: lastReply)
        lastError = roundTrips.isEmpty ? "No reply to any of \(attempts) status requests." : nil
    }

    nonisolated static func summarizeLinkCheck(attempts: Int, roundTrips: [TimeInterval], lastReply: StatusResponse?, now: Date = .now) -> LinkCheckResult {
        LinkCheckResult(
            attempts: attempts,
            replies: roundTrips.count,
            averageRoundTrip: roundTrips.isEmpty ? nil : roundTrips.reduce(0, +) / Double(roundTrips.count),
            repeaterHeardRSSI: lastReply?.lastRSSI,
            repeaterNoiseFloor: lastReply?.noiseFloor,
            checkedAt: now
        )
    }

    /// Reads the repeater's region list with the binary regions request
    /// (anonymous; no login needed).
    func requestRegions(from contact: PersistedContact) async {
        guard let session, let meshContact = contact.meshContact else { return }
        isWorkingOnRegions = true
        defer { isWorkingOnRegions = false }
        do {
            lastRegions = try await session.requestRegions(from: meshContact)
            lastError = nil
        } catch {
            lastError = "Couldn't read regions: \(error.userMessage)"
        }
    }

    /// Adds a region (under `parent`, or the top level), allows flooding
    /// for it, saves, and reads the list back. Grammar and replies checked
    /// against the firmware's CommonCLI.cpp (`region put <name> [parent]`,
    /// `region allowf`, `region save`); each reply is in the console.
    func addRegion(_ name: String, parent: String?, to contact: PersistedContact) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isLoggedIn(to: contact), !name.isEmpty, !name.contains(" ") else {
            lastError = isLoggedIn(to: contact) ? "Region names can't contain spaces." : "Log in before changing regions."
            return
        }
        // The firmware defaults a missing parent to the top-level region.
        let put = parent.map { "region put \(name) \($0)" } ?? "region put \(name)"
        await runRegionCommands([put, "region allowf \(name)", "region save"], on: contact)
    }

    /// Removes a region (it must have no child regions), saves, and reads
    /// the list back.
    func removeRegion(_ name: String, from contact: PersistedContact) async {
        guard isLoggedIn(to: contact) else {
            lastError = "Log in before changing regions."
            return
        }
        await runRegionCommands(["region remove \(name)", "region save"], on: contact)
    }

    /// The firmware's CLI failures read "ERR: …", "Err - …" or, for
    /// `time`, "(ERR: …)"; its successes start with "OK".
    nonisolated static func isErrorReply(_ reply: String) -> Bool {
        let trimmed = reply.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "("))
        return trimmed.uppercased().hasPrefix("ERR")
    }

    private func runRegionCommands(_ commands: [String], on contact: PersistedContact) async {
        isWorkingOnRegions = true
        lastError = nil
        for command in commands {
            let reply = await commandReply(command, to: contact)
            if let reply, Self.isErrorReply(reply) {
                lastError = "\(command): \(reply)"
                break
            }
            if reply == nil {
                lastError = "No reply to \(command)."
                break
            }
        }
        // Read back what the repeater actually holds, whatever happened.
        await requestRegions(from: contact)
    }

    func loadSavedPassword(for contact: PersistedContact) -> String {
        if let existing = keychainPassword(for: contact.publicKeyHex) {
            return existing
        }
        return ""
    }

    func setPasswordPersistence(password: String, for contact: PersistedContact, enabled: Bool) {
        setRememberedPassword(password: password, for: contact, enabled: enabled)
    }

    func clearSavedPassword(for contact: PersistedContact) {
        _ = deleteKeychainPassword(for: contact.publicKeyHex)
    }

    /// Sends read-back-style commands for each radio setting and waits for CLI responses
    /// to populate fields in `lastQueriedRadioSettings`. This is best effort.
    func readCurrentSettings(from contact: PersistedContact) async {
        guard isLoggedIn(to: contact), let key = Data(hexString: contact.publicKeyHex) else {
            lastError = "Log in before reading current settings."
            return
        }
        isLoadingSettings = true
        // `get radio` is the documented atomic read for frequency, bandwidth,
        // spreading factor, and coding rate. TX power is queried separately
        // because some repeater firmware does not expose it remotely.
        pendingRadioQueries = [.frequency, .bandwidth, .spreadingFactor, .codingRate]
        lastQueriedRadioSettings = QueriedRadioSettings()
        lastError = nil
        lastReplySummary = "Starting read..."
        ensureLiveLogListening(for: key)

        let probes = [
            (command: "get radio", expected: "radio parameters", required: true),
            (command: "get tx", expected: "TX power", required: false)
        ]
        for probe in probes {
            let probeStart = Date()
            await sendCommand(probe.command, to: contact)
            // The command and its reply already echo through the console via
            // the normal send/reply paths — internal probe bookkeeping stays
            // out of the user-facing log. Only a genuine timeout is worth a
            // visible line.
            if await waitForReplySnapshot(since: probeStart) == nil {
                commandLog.append(CommandLogEntry(text: "No reply to \(probe.command) within 2 seconds (\(probe.expected))", isOutgoing: false))
            }
            try? await Task.sleep(for: .milliseconds(150))
        }

        let missingRadioSettings = !pendingRadioQueries.isEmpty
        isLoadingSettings = false
        if missingRadioSettings {
            lastError = "The repeater did not return a valid radio settings reply."
            lastReplySummary = "Radio settings were not read; see command log."
        } else {
            lastError = nil
            if lastQueriedRadioSettings.txPowerDBm == nil {
                lastReplySummary = "Radio settings read. TX power was not reported."
            } else {
                lastReplySummary = "Read complete."
            }
        }
        pendingRadioQueries.removeAll()
    }

    /// Remote radio changes use the documented full `set radio` command so a
    /// partial edit cannot leave the repeater with an accidental configuration.
    func setRadioRemotely(
        frequencyMHz: Double?, bandwidthKHz: Double?, spreadingFactor: Int?, codingRate: Int?, txPowerDBm: Int?,
        contact: PersistedContact
    ) async {
        let radioValues = [frequencyMHz, bandwidthKHz, spreadingFactor.map(Double.init), codingRate.map(Double.init)]
        let hasRadioChange = radioValues.contains { $0 != nil }
        let hasCompleteRadioConfiguration = radioValues.allSatisfy { $0 != nil }

        guard !hasRadioChange || hasCompleteRadioConfiguration else {
            lastError = "Enter frequency, bandwidth, spreading factor, and coding rate together before applying remote radio settings."
            return
        }

        var commands: [String] = []
        if let frequencyMHz, let bandwidthKHz, let spreadingFactor, let codingRate {
            commands.append("set radio \(frequencyMHz),\(bandwidthKHz),\(spreadingFactor),\(codingRate)")
        }
        if let txPowerDBm { commands.append("set tx \(txPowerDBm)") }
        for command in commands {
            await sendCommand(command, to: contact)
        }
        // Read back what the repeater stored ("set radio" saves the new
        // values, applied after its next reboot), so the fields show the
        // repeater's settings rather than what was typed.
        if !commands.isEmpty {
            try? await Task.sleep(for: .milliseconds(300))
            await readCurrentSettings(from: contact)
        }
    }

    /// One entry in the console's command completion list.
    struct CommandReference: Identifiable {
        let usage: String
        let description: String
        let insertionText: String
        var id: String { usage }

        init(_ usage: String, _ description: String, insertionText: String? = nil) {
            self.usage = usage
            self.description = description
            self.insertionText = insertionText ?? usage
        }
    }

    /// Commands offered as completions in the repeater console. The first
    /// group is what this app already sends successfully; the rest follow
    /// MeshCore's documented repeater CLI but aren't verified against every
    /// firmware version, so a repeater may answer "unknown command".
    static let commandReference: [CommandReference] = [
        CommandReference("get radio", "frequency, bandwidth, SF and CR"),
        CommandReference("get tx", "TX power"),
        CommandReference("set radio <freqMHz>,<bwKHz>,<sf>,<cr>", "set radio parameters", insertionText: "set radio "),
        CommandReference("set tx <dBm>", "set TX power", insertionText: "set tx "),
        CommandReference("reboot", "reboot the repeater"),
        CommandReference("ver", "firmware version"),
        CommandReference("clock", "show the repeater's clock"),
        CommandReference("clock sync", "set the clock from the companion node"),
        CommandReference("time <epoch>", "set the clock to a Unix time", insertionText: "time "),
        CommandReference("region get <*|name>", "look up a region", insertionText: "region get "),
        CommandReference("region put <name> [parent]", "add or update a region", insertionText: "region put "),
        CommandReference("region remove <name>", "remove a region with no children", insertionText: "region remove "),
        CommandReference("region allowf <*|name>", "allow flooding for a region", insertionText: "region allowf "),
        CommandReference("region denyf <*|name>", "deny flooding for a region", insertionText: "region denyf "),
        CommandReference("region save", "save the region map"),
        CommandReference("get advert.loc", "location in adverts: none, share or prefs (v1.19+)"),
        CommandReference("set advert.loc <none|share|prefs>", "none, live GPS position, or saved position (v1.19+)", insertionText: "set advert.loc "),
        CommandReference("set ro.password <password>", "read-only login password; no password turns it off; repeaters and sensors (v1.19+)", insertionText: "set ro.password "),
        CommandReference("get guest.password", "room guest password"),
        CommandReference("get lat", "saved latitude"),
        CommandReference("get lon", "saved longitude"),
        CommandReference("gps", "GPS state, activity, last fix and mode (v1.19+)"),
        CommandReference("gps period <0|30m|1h|1d>", "acquire periodically; 0 = continuous (v1.19+)", insertionText: "gps period "),
        CommandReference("gps once", "get one fix now; add -s to also set the clock (v1.19+)", insertionText: "gps once"),
        CommandReference("gps fix", "last fix and its age (v1.19+)"),
        CommandReference("gps sync", "set the clock from GPS time"),
        CommandReference("gps setloc", "save the current GPS position as the node's location"),
        CommandReference("advert", "send an advertisement"),
        CommandReference("neighbors", "list heard neighbours"),
        CommandReference("get name", "advertised name"),
        CommandReference("set name <name>", "rename the repeater", insertionText: "set name "),
        CommandReference("stats-core", "core counters"),
        CommandReference("stats-radio", "radio counters"),
        CommandReference("stats-packets", "packet counters"),
        CommandReference("log start", "start packet logging"),
        CommandReference("log stop", "stop packet logging"),
    ]

    /// Completions for the Remote CLI console on another companion (v1.18+).
    /// Only runs if that node granted us Remote CLI. These come from the
    /// firmware's companion `handleCommand` plus its radio/Wi-Fi command set.
    static let companionCommandReference: [CommandReference] = [
        CommandReference("ver", "firmware version"),
        CommandReference("board", "board manufacturer"),
        CommandReference("get name", "advertised name"),
        CommandReference("set name <name>", "rename the node", insertionText: "set name "),
        CommandReference("get wifi.status", "Wi-Fi state (v1.18+)"),
        CommandReference("get tz.offset", "display clock UTC offset in hours (v1.18+)"),
        CommandReference("gps diag", "GPS diagnostics (v1.18+)"),
        CommandReference("advert", "send an advertisement"),
        CommandReference("reboot", "reboot the node"),
    ]

    func rebootRemotely(_ contact: PersistedContact) async {
        await sendCommand("reboot", to: contact)
    }

    /// Room-server logins otherwise time out silently in the background —
    /// there's no UI action that keeps them open the way an active CLI
    /// console session does for a repeater. The callback supplies the newest
    /// durable Room post timestamp so reconnects request any missed posts.
    private func startKeepAlive(for key: Data) {
        keepAliveTask?.cancel()
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled, let self, let session = self.session else { return }
                _ = try? await session.sendKeepAlive(to: key, syncSince: self.roomSyncSince(key))
            }
        }
    }

    private func startLiveLogListening(for key: Data) {
        guard let session else { return }
        let keyPrefix = key.prefix(6)
        liveLogKeyPrefix = keyPrefix
        liveLogTask?.cancel()
        liveLogTask = Task { [weak self] in
            let filter = EventFilter.eventType { event in
                switch event {
                case let .contactMessageReceived(msg):
                    return msg.senderPublicKeyPrefix.starts(with: keyPrefix)
                case let .statusResponse(resp):
                    return resp.publicKeyPrefix.starts(with: keyPrefix)
                case let .telemetryResponse(resp):
                    return resp.publicKeyPrefix.starts(with: keyPrefix)
                default:
                    return false
                }
            }
            let stream = await session.events(filter: filter)
            for await event in stream {
                await MainActor.run {
                    self?.recordLive(event, sourcePublicKeyPrefix: keyPrefix.hexString)
                }
            }
        }
    }

    private func startListening(for key: Data) {
        guard let session else { return }
        replyTask?.cancel()
        replyTask = Task { [weak self] in
            let keyPrefix = key.prefix(6)
            let filter = EventFilter.contactMessage(fromPrefix: keyPrefix)
            let stream = await session.events(filter: filter)
            for await event in stream {
                guard let self else { continue }
                switch event {
                case let .contactMessageReceived(msg):
                    guard msg.senderPublicKeyPrefix.starts(with: keyPrefix) else { continue }
                    let shown = self.redactNextReply ? Self.redactedReply : msg.text
                    self.recordReplySummary(kind: "contactMessage", payload: msg.text, displayed: shown, sourcePublicKeyPrefix: keyPrefix.hexString)
                    self.commandLog.append(CommandLogEntry(text: shown, isOutgoing: false))
                    applyParsedRadioValues(from: msg.text)
                default:
                    continue
                }
            }
        }
    }

    private func applyParsedRadioValues(from output: String) {
        guard isLoadingSettings else { return }
        let lines = output.split(whereSeparator: { $0.isNewline })
        for line in lines {
            // CLI replies arrive prefixed with "> " (e.g. "> 22", "> 910.5,62.5,7,8").
            // Strip it before matching, otherwise a bare-value reply like
            // TX power's "> 22" fails isBareInteger and never parses.
            var text = line.lowercased().trimmingCharacters(in: .whitespaces)
            while text.hasPrefix(">") {
                text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            // `get radio` returns a bare compact tuple on stock firmware,
            // e.g. `910.525,62.5,7,8`; other builds prepend `radio:`.
            // Accept both forms rather than requiring the optional label.
            if isRadioTuple(text), let values = extractNumbers(from: text), values.count == 4 {
                if matchesPending(.frequency) {
                    lastQueriedRadioSettings.frequencyMHz = values[0]
                    completePendingQuery(.frequency)
                }
                if matchesPending(.bandwidth) {
                    lastQueriedRadioSettings.bandwidthKHz = values[1]
                    completePendingQuery(.bandwidth)
                }
                if matchesPending(.spreadingFactor) {
                    lastQueriedRadioSettings.spreadingFactor = Int(values[2])
                    completePendingQuery(.spreadingFactor)
                }
                if matchesPending(.codingRate) {
                    lastQueriedRadioSettings.codingRate = Int(values[3])
                    completePendingQuery(.codingRate)
                }
            }
            if (text.contains("freq") || text.contains("frequency")) && matchesPending(.frequency) {
                if let frequency = extractFirstDouble(from: text) {
                    lastQueriedRadioSettings.frequencyMHz = frequency
                    completePendingQuery(.frequency)
                }
            }
            if (text.contains("bw") || text.contains("bandwidth")) && matchesPending(.bandwidth) {
                if let bandwidth = extractFirstDouble(from: text) {
                    lastQueriedRadioSettings.bandwidthKHz = bandwidth
                    completePendingQuery(.bandwidth)
                }
            }
            if (text.contains("spreading") || text.contains(" sf") || text.contains("sf ")) && matchesPending(.spreadingFactor) {
                if let sf = extractFirstInt(from: text) {
                    lastQueriedRadioSettings.spreadingFactor = sf
                    completePendingQuery(.spreadingFactor)
                }
            }
            if (text.contains("coding") || text.contains(" cr") || text.contains("cr ") || text.hasPrefix("cr")) && matchesPending(.codingRate) {
                if let cr = extractFirstInt(from: text) {
                    lastQueriedRadioSettings.codingRate = cr
                    completePendingQuery(.codingRate)
                }
            }
            if (text.contains("txpower") || text.contains("tx power") || text.contains("tx pwr") || text.hasPrefix("tx") || isBareInteger(text)) {
                if let tx = extractFirstInt(from: text) {
                    lastQueriedRadioSettings.txPowerDBm = tx
                }
            }
        }
    }

    private func matchesPending(_ query: RadioSettingQuery) -> Bool {
        pendingRadioQueries.contains(query)
    }

    private func completePendingQuery(_ query: RadioSettingQuery) {
        pendingRadioQueries.removeAll { $0 == query }
    }

    /// `displayed` replaces `payload` everywhere it's shown or stored
    /// (summary, live log); `lastReplyText` keeps the real reply for the
    /// caller that asked for it.
    private func recordReplySummary(kind: String, payload: String, displayed: String? = nil, sourcePublicKeyPrefix: String) {
        let shown = displayed ?? payload
        lastReplyTimestamp = Date()
        lastReplyText = payload
        lastReplySummary = "\(kind): \(shown)"
        addLiveLog(level: "reply", text: "\(kind): \(shown)", sourcePublicKeyPrefix: sourcePublicKeyPrefix)
    }

    private func recordLive(_ event: MeshEvent, sourcePublicKeyPrefix: String) {
        addLiveLog(level: event.caseName, text: describeForLiveLog(event), sourcePublicKeyPrefix: sourcePublicKeyPrefix)
    }

    private func addLiveLog(level: String, text: String, sourcePublicKeyPrefix: String) {
        let entry = LiveLogEntry(level: level, text: text, sourcePublicKeyPrefix: sourcePublicKeyPrefix)
        liveLog.append(entry)
        persist(entry)
        if liveLog.count > Self.liveLogCapacity {
            liveLog.removeFirst(liveLog.count - Self.liveLogCapacity)
        }
    }

    private func restorePersistedLiveLog(sourcePublicKeyPrefix: String) {
        let decoder = JSONDecoder()
        let raw = logStore(for: sourcePublicKeyPrefix).loadLines(limit: Self.persistedLiveLogCapacity)
        var restored: [LiveLogEntry] = []
        for line in raw {
            guard let data = line.data(using: .utf8),
                  let persisted = try? decoder.decode(PersistedLiveLogEntry.self, from: data) else {
                continue
            }
            restored.append(LiveLogEntry(level: persisted.level, text: persisted.text, sourcePublicKeyPrefix: persisted.sourcePublicKeyPrefix ?? sourcePublicKeyPrefix, sentAt: persisted.sentAt))
        }
        if !restored.isEmpty {
            liveLog = restored.sorted(by: { $0.sentAt < $1.sentAt })
            if liveLog.count > Self.liveLogCapacity {
                liveLog.removeFirst(liveLog.count - Self.liveLogCapacity)
            }
        }
    }

    private func persist(_ entry: LiveLogEntry) {
        let persisted = PersistedLiveLogEntry(sentAt: entry.sentAt, level: entry.level, text: entry.text, sourcePublicKeyPrefix: entry.sourcePublicKeyPrefix)
        guard let payload = try? JSONEncoder().encode(persisted),
              let line = String(data: payload, encoding: .utf8) else { return }
        logStore(for: entry.sourcePublicKeyPrefix).append(line)
    }

    func clearLiveLog() {
        liveLog.removeAll()
        loadedLogSources.removeAll()
        liveLogStores.removeAll()
    }

    private func activateLogSource(for key: Data) {
        let source = key.prefix(6).hexString
        guard loadedLogSources.insert(source).inserted else { return }
        restorePersistedLiveLog(sourcePublicKeyPrefix: source)
    }

    private func logStore(for sourcePublicKeyPrefix: String) -> PersistentLogStore {
        if let existing = liveLogStores[sourcePublicKeyPrefix] { return existing }
        let store = PersistentLogStore(fileName: "\(MeshLogStorage.FileName.repeaterPrefix)\(sourcePublicKeyPrefix).jsonl")
        liveLogStores[sourcePublicKeyPrefix] = store
        return store
    }

    private func describeForLiveLog(_ event: MeshEvent) -> String {
        switch event {
        case let .statusResponse(resp):
            return "status battery=\(resp.battery) queue=\(resp.txQueueLength) noiseFloor=\(resp.noiseFloor)dBm uptime=\(resp.uptime)s"
        case let .telemetryResponse(resp):
            let values = resp.dataPoints.prefix(3).map { "\($0.typeName): \($0.formattedValue)" }
            let summary = values.joined(separator: ", ")
            return "telemetry points=\(resp.dataPoints.count): \(summary)"
        case let .contactMessageReceived(msg):
            // CLI replies are what this log is for. Anything else from the
            // node is a person's direct message: this log is persisted to
            // disk (and fed to Siri analysis), so its text isn't kept.
            guard msg.textType == TextType.cliData.rawValue else {
                return "\(msg.senderPublicKeyPrefix.hexString): [direct message, \(msg.text.count) characters, not logged]"
            }
            return "\(msg.senderPublicKeyPrefix.hexString): \(msg.text)"
        case let .ok(value):
            if let value { return "ok value=\(value)" }
            return "ok"
        case let .error(code):
            return "error \(code.map(String.init(describing:)) ?? "nil")"
        case let .acknowledgement(code, tripTime):
            let tripText = tripTime.map(String.init) ?? "nil"
            return "ack code=\(code.hexString) tripTimeMs=\(tripText)"
        case let .parseFailure(_, reason):
            return "parseFailure: \(reason)"
        default:
            return String(describing: event)
        }
    }

    private func ensureLiveLogListening(for key: Data) {
        let prefix = key.prefix(6)
        if liveLogKeyPrefix == prefix && liveLogTask != nil { return }
        startLiveLogListening(for: key)
    }

    private func waitForReplySnapshot(since startTime: Date) async -> String? {
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(100))
            guard let timestamp = lastReplyTimestamp, timestamp >= startTime else { continue }
            return [lastReplySummary, lastReplyText].compactMap { $0 }.joined(separator: " ")
        }
        return nil
    }

    private func extractFirstDouble(from text: String) -> Double? {
        extractNumbers(from: text)?.first
    }

    private func isRadioTuple(_ text: String) -> Bool {
        text.contains("radio") || text.split(separator: ",").count == 4
    }

    private func isBareInteger(_ text: String) -> Bool {
        Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
    }

    private func extractNumbers(from text: String) -> [Double]? {
        let values = text.split(whereSeparator: { !$0.isNumber && $0 != "." && $0 != "-" }).compactMap(Double.init)
        return values.isEmpty ? nil : values
    }

    private func extractFirstInt(from text: String) -> Int? {
        for token in text.split(whereSeparator: { !$0.isNumber && $0 != "-" }) {
            if let value = Int(token) {
                return value
            }
        }
        return nil
    }

    private func keychainPassword(for account: String) -> String? {
        Self.keychainPassword(for: account)
    }

    private func setRememberedPassword(password: String, for contact: PersistedContact, enabled: Bool) {
        if enabled && !password.isEmpty {
            _ = saveKeychainPassword(password, for: contact.publicKeyHex)
        } else {
            clearSavedPassword(for: contact)
        }
    }

    private func saveKeychainPassword(_ password: String, for account: String) -> Bool {
        Self.saveKeychainPassword(password, for: account)
    }

    private func deleteKeychainPassword(for account: String) -> Bool {
        Self.deleteKeychainPassword(for: account)
    }

    // MARK: - Saved passwords (static — usable without a live session)

    /// Maintained alongside the Keychain itself so a "Saved Passwords"
    /// management view can list every remembered repeater/room across
    /// every device profile without an active session, and without a live
    /// `SecItemCopyMatching` enumeration query (supported, but this is
    /// simpler and matches how other small local indices already work in
    /// this app, e.g. `CannedMessageStore`).
    private static let keychainServiceName = "com.swiftmesh.repeateradmin.password"
    private static let rememberedAccountsKey = "repeaterAdminRememberedPublicKeyHexes"

    static var rememberedPublicKeyHexes: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: rememberedAccountsKey) ?? [])
    }

    /// Forgets a saved password by public key hex alone, for a management
    /// view with no live session or contact object in hand.
    static func forgetSavedPassword(publicKeyHex: String) {
        _ = deleteKeychainPassword(for: publicKeyHex)
    }

    private static func keychainPassword(for account: String) -> String? {
        guard let value = SecureKeychain.read(service: keychainServiceName, account: account), !value.isEmpty else {
            return nil
        }
        return value
    }

    private static func saveKeychainPassword(_ password: String, for account: String) -> Bool {
        let succeeded = SecureKeychain.write(password, service: keychainServiceName, account: account)
        if succeeded {
            var accounts = rememberedPublicKeyHexes
            accounts.insert(account)
            UserDefaults.standard.set(Array(accounts), forKey: rememberedAccountsKey)
        }
        return succeeded
    }

    private static func deleteKeychainPassword(for account: String) -> Bool {
        let succeeded = SecureKeychain.delete(service: keychainServiceName, account: account)
        // Removed from the index regardless of whether an item actually
        // existed to delete — the index must never claim a saved password
        // that the Keychain doesn't actually have.
        var accounts = rememberedPublicKeyHexes
        accounts.remove(account)
        UserDefaults.standard.set(Array(accounts), forKey: rememberedAccountsKey)
        return succeeded
    }
}

private struct PersistedLiveLogEntry: Codable {
    let sentAt: Date
    let level: String
    let text: String
    let sourcePublicKeyPrefix: String?
}

struct QueriedRadioSettings: Equatable {
    var frequencyMHz: Double?
    var bandwidthKHz: Double?
    var spreadingFactor: Int?
    var codingRate: Int?
    var txPowerDBm: Int?
}

private enum RadioSettingQuery: CaseIterable {
    case frequency
    case bandwidth
    case spreadingFactor
    case codingRate
    case txPowerDBm

    var command: String {
        switch self {
        case .frequency:
            "get freq"
        case .bandwidth:
            "get bw"
        case .spreadingFactor:
            "get sf"
        case .codingRate:
            "get cr"
        case .txPowerDBm:
            "get txpower"
        }
    }

    var expectedProbeToken: String {
        switch self {
        case .frequency:
            "freq"
        case .bandwidth:
            "bw"
        case .spreadingFactor:
            "sf"
        case .codingRate:
            "cr"
        case .txPowerDBm:
            "txpower"
        }
    }
}
