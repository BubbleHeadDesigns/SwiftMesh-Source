//
//  DeviceConnection.swift
//  SwiftMesh
//
//  One connected (or reconnecting) MeshCore node: owns the transport +
//  `MeshCoreSession` pair and re-creates both on failure with a capped
//  exponential backoff. A `MeshCoreSession` cannot be restarted after
//  `stop()` (per its own doc comments), so reconnecting means constructing
//  a fresh session over a fresh transport each attempt, not resuming the
//  old one.
//
//  NOTE: first pass, not yet exercised against real hardware.
//

import Foundation
import MeshCore
import Observation

/// Which physical layer a `DeviceConnection` talks over. Kept separate from
/// the `MeshTransport` instance itself since reconnecting requires building
/// a brand new transport each attempt.
public enum TransportKind: Sendable, Hashable {
    case bluetooth(deviceID: UUID)
    case wifi(host: String, port: UInt16)
    #if os(macOS)
    case serial(path: String)
    #endif

    /// Stable identity for `DeviceProfile`/persisted-row keys — survives
    /// relaunch, unlike `DeviceConnection.id` which is a fresh UUID per run.
    var profileID: String {
        switch self {
        case let .bluetooth(deviceID): "ble:\(deviceID.uuidString)"
        case let .wifi(host, port): "wifi:\(host.lowercased()):\(port)"
        #if os(macOS)
        case let .serial(path): "serial:\(path)"
        #endif
        }
    }
}

/// Progress reported by the initial contact mirror and queued-message drain.
public struct ConnectionSyncProgress: Equatable, Sendable {
    public var contactsLoaded = 0
    public var contactsTotal: Int?
    public var isSyncingContacts = false
    public var messagesLoaded = 0
    public var isSyncingMessages = false

    public var isActive: Bool { isSyncingContacts || isSyncingMessages }

    static let idle = ConnectionSyncProgress()
}

/// One-shot signal used by `DeviceConnection.waitBounded`: whichever of the
/// task or the timeout fires first resumes the waiter; the other is a no-op.
@MainActor
private final class WaitGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var fired = false

    func install(_ continuation: CheckedContinuation<Void, Never>) {
        if fired {
            continuation.resume()
        } else {
            self.continuation = continuation
        }
    }

    /// Returns `true` only for the first call.
    @discardableResult
    func fire() -> Bool {
        guard !fired else { return false }
        fired = true
        continuation?.resume()
        continuation = nil
        return true
    }
}

@MainActor
@Observable
public final class DeviceConnection: Identifiable {
    public let id = UUID()
    /// Mutable so a node rename (Device tab > Identity > Save Name) shows up
    /// in the device sidebar and widgets immediately — this used to be `let`,
    /// so a renamed node kept its old name everywhere until the profile was
    /// removed and re-added. Update via `DeviceHub.rename(_:to:)`, which also
    /// persists the new name to the saved `DeviceProfile`.
    public internal(set) var displayName: String
    public let kind: TransportKind

    public private(set) var state: ConnectionState = .disconnected
    public private(set) var deviceInfo: DeviceCapabilities?
    public private(set) var selfInfo: SelfInfo?
    public private(set) var batteryInfo: BatteryInfo?
    private(set) var batteryObservedAt: Date?
    public private(set) var lastError: String?
    public private(set) var reconnectAttempt = 0
    public private(set) var needsPairingRecovery = false
    var hasUnsavedIncomingMessages = false
    public private(set) var syncProgress: ConnectionSyncProgress = .idle

    private var session: MeshCoreSession?
    private let makeTransport: @Sendable () async -> any MeshTransport
    private var stateTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    // A restored link may arrive before the hub has selected a profile.
    // Only an explicit connect request arms background recovery.
    private var wantsConnection = false
    /// The session reports `.connected` as soon as the Bluetooth or TCP
    /// link opens, before the node has answered appStart. Shown as-is, a
    /// Wi-Fi profile pointed at the wrong address (any listening port)
    /// read "Connected" with no node behind it. While the handshake is
    /// pending, that `.connected` is held and the state stays
    /// connecting/reconnecting; it is released once start() succeeds.
    // A stream ending and appStart throwing can describe the same outage.
    private var sessionEnded = false
    private var handshakePending = false
    private var traceID = ""
    private var startedAt = ContinuousClock.now

    private func trace(_ event: String) {
        bleLog("session=\(traceID) elapsed=\(startedAt.duration(to: .now)) \(event)")
    }
    private var connectedHeldDuringHandshake = false

    /// Identifies the in-flight `startSession` attempt `attemptWatchdogTask`
    /// is watching — see `startSession(reconnectingAttempt:)`.
    private var currentAttemptID: UUID?
    private var attemptWatchdogTask: Task<Void, Never>?

    private static let baseBackoff: Duration = .seconds(1)
    /// The BLE connect phase already has its own 15s timeout
    /// (`BLECentral.connect(to:)`) and the appStart handshake after that is
    /// normally sub-second. An attempt still unresolved this long after
    /// `startSession` kicked it off has hung somewhere neither of those
    /// timeouts reaches.
    private static let attemptStaleAfter: Duration = .seconds(30)

    /// Called with each freshly built session, right after it's assigned —
    /// before `start()` — so a listener can attach its own event
    /// subscriptions from the very first event onward. `DeviceHub` uses
    /// this to (re)attach `DeviceServices` on every reconnect.
    public var onNewSession: ((MeshCoreSession) -> Void)?
    public var onConnectionStateChanged: ((DeviceConnection, ConnectionState) -> Void)?
    /// Fired once `selfInfo` actually resolves — always strictly after
    /// `onNewSession`, since fetching it requires `start()` to have
    /// completed first. `DeviceHub` uses this to give `MessagingCenter`
    /// the node's real advertised name for mention matching once it's
    /// actually known, rather than whatever `selfInfo` held (usually
    /// nil, on a first-ever connection) at `onNewSession` time.
    public var onSelfInfoUpdated: ((SelfInfo) -> Void)?
    /// Fired at the start of an explicit `disconnect()` so the transport
    /// layer can stop auto-reconnecting (BLE keeps a pending connect alive
    /// across app suspension otherwise).
    var onUserDisconnect: (() -> Void)?
    /// After explicit stop, only if a new session has not taken ownership.
    var onSessionStopped: (() -> Void)?
    /// True from the moment `startSession` begins an attempt until that
    /// attempt resolves (`.connected`, `.failed` or `.disconnected`). While it
    /// is set, `connect()` and `linkBecameAvailable()` leave the attempt alone:
    /// restarting a session mid-handshake throws away the link it is bringing
    /// up and restarts the whole contact/message sync.
    private var attemptInFlight = false
    /// Whether a "not receiving messages" reminder is pending for the
    /// current outage (see NotificationManager.scheduleConnectionLostReminder).
    private var connectionLostReminderScheduled = false

    public var profileID: String { kind.profileID }

    init(displayName: String, kind: TransportKind, makeTransport: @escaping @Sendable () async -> any MeshTransport) {
        self.displayName = displayName
        self.kind = kind
        self.makeTransport = makeTransport
    }

    /// Session access for higher-level features (messaging, contacts, node
    /// config, ...). `nil` while disconnected.
    public var currentSession: MeshCoreSession? { session }

    /// Asks the node for its current info (name, radio, policy flags) and
    /// capabilities (path hash mode, client repeat). Both are otherwise only
    /// read once at connect, so settings saved since — or changed from
    /// another app — went unseen until a reconnect. Call after any settings
    /// change so the app shows what the node actually stored. Returns false
    /// if not connected or the node didn't answer.
    @discardableResult
    public func refreshNodeInfo() async -> Bool {
        guard let session, state == .connected,
              let info = try? await session.sendAppStart(), self.session === session else { return false }
        selfInfo = info
        onSelfInfoUpdated?(info)
        if let capabilities = try? await session.queryDevice(), self.session === session {
            deviceInfo = capabilities
        }
        return true
    }

    public func connect() {
        // Already up, or already coming up: nothing to do. RootView, the
        // scanner and DeviceHub can all re-issue connect() for the same
        // device, and without this guard that tore down a live session (or
        // one mid-handshake) just to rebuild it. A genuinely stuck attempt is
        // restarted by the attempt watchdog through `restartAttempt()`, which
        // bypasses this check.
        if case .connected = state, wantsConnection { return }
        if attemptInFlight { return }
        restartAttempt()
    }

    /// A one-shot queue signal may have arrived while the process was suspended.
    /// Only the selected radio may use this path. Auto-fetch stays off until
    /// MessagingCenter has installed its reliable message subscription.
    func resumeAfterBackground() {
        guard wantsConnection, !needsPairingRecovery, !attemptInFlight else { return }
        if state == .connected, let session, !sessionEnded {
            Task { [weak self] in
                guard let self, self.session === session, self.state == .connected,
                      self.wantsConnection, !self.sessionEnded else { return }
                await session.requestMessageDrain()
            }
        } else if case .reconnecting = state, reconnectAttempt > 0 {
            // Expedite a sleeping retry without resetting its backoff history.
            reconnectTask?.cancel()
            reconnectTask = nil
            startSession(reconnectingAttempt: reconnectAttempt)
        }
    }

    /// Starts a fresh attempt unconditionally, resetting the backoff.
    private func restartAttempt() {
        wantsConnection = true
        reconnectAttempt = 0
        needsPairingRecovery = false
        reconnectTask?.cancel()
        startSession(reconnectingAttempt: nil)
    }

    /// The transport brought a link up with no connect attempt waiting on it
    /// — e.g. iOS completed a pending BLE reconnect after the node came back
    /// in range, possibly while the app was in the background. Start a
    /// session over it now instead of waiting out the backoff timer.
    func linkBecameAvailable() {
        guard wantsConnection, !needsPairingRecovery else { return }
        if case .connected = state { return }
        // A session start already in flight is the one this link belongs to
        // (it picks the ready link up in `BLECentral.connect(to:)`); starting
        // another tears it down mid-handshake. A link arriving while we only
        // wait out a backoff is not part of any attempt, so use it now rather
        // than leaving it idle until the timer fires.
        if attemptInFlight { return }
        bleLog("DeviceConnection[\(displayName)] transport link available — starting session now")
        reconnectTask?.cancel()
        reconnectAttempt = 0
        startSession(reconnectingAttempt: nil)
    }

    public func disconnect() async {
        onUserDisconnect?()
        wantsConnection = false
        attemptInFlight = false
        connectionLostReminderScheduled = false
        NotificationManager.shared.cancelConnectionLostReminder(deviceProfileID: profileID)
        currentAttemptID = nil
        attemptWatchdogTask?.cancel()
        attemptWatchdogTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        stateTask?.cancel()
        stateTask = nil
        startTask?.cancel()
        startTask = nil
        // Take the session out BEFORE awaiting its stop(): a Connect tapped
        // while stop() is suspended starts a new attempt that assigns a new
        // session, which this used to nil out afterwards, orphaning a live
        // session (holding the link) while the UI said Disconnected.
        let stopping = session
        session = nil
        if let stopping {
            let stop = Task { await stopping.stop() }
            await waitBounded(for: stop, timeout: .seconds(8), what: "explicit session stop")
        }
        // A new attempt began while stopping (connect() sets a fresh
        // attempt ID); its state is its own to report.
        guard currentAttemptID == nil, !wantsConnection else { return }
        onSessionStopped?()
        let publish = state != .disconnected
        state = .disconnected
        reconnectAttempt = 0
        needsPairingRecovery = false
        syncProgress = .idle
        if publish { onConnectionStateChanged?(self, .disconnected) }
    }

    private func startSession(reconnectingAttempt: Int?) {
        // Tear the previous session down COMPLETELY before building its
        // replacement. This used to abandon the old session in place and
        // cancel its in-flight start(); the package reacts to that
        // cancellation by disconnecting its transport, which — because the
        // old and new transports shared one CoreBluetooth peripheral link —
        // dropped the *new* session's link a second or two after it had
        // connected. Confirmed live against a real node: every
        // didDisconnectPeripheral carried error=nil (a local, self-inflicted
        // disconnect), and the link "cycled" indefinitely with each
        // reconnect sabotaging the next. The node was never the problem.
        attemptInFlight = true
        let previousStart = startTask
        let previousSession = session
        previousStart?.cancel()
        stateTask?.cancel()
        stateTask = nil
        syncProgress = .idle
        session = nil

        // Watchdog for THIS specific attempt, self-contained rather than
        // relying on any external trigger. A previous fix tried kicking a
        // stuck connection from SwiftMeshApp's scenePhase handler on every
        // foreground resume — confirmed live it still didn't recover a
        // connection stuck since an overnight drop, because that handler
        // lives on RootView, which doesn't exist until `hub` is ready; on
        // a cold launch scenePhase reaches .active before that, so the
        // handler never even sees the transition it was meant to react to.
        // Scoping the watchdog to the attempt itself works regardless of
        // when or how the app launched.
        let attemptID = UUID()
        currentAttemptID = attemptID
        attemptWatchdogTask?.cancel()
        attemptWatchdogTask = Task { [weak self] in
            try? await Task.sleep(for: Self.attemptStaleAfter)
            guard let self, !Task.isCancelled, self.wantsConnection else { return }
            guard self.currentAttemptID == attemptID else { return }
            switch self.state {
            case .connecting, .reconnecting:
                bleLog("DeviceConnection[\(self.displayName)] attempt stuck for over \(Self.attemptStaleAfter) — forcing a fresh reconnect")
                self.restartAttempt()
            case .disconnected, .connected, .failed:
                break
            }
        }

        startTask = Task { [weak self] in
            guard let self else { return }
            // Both waits are bounded. Either can hang for good on a dead BLE
            // link (a stale write that never completes holds the session's
            // request serializer, so `stop()` never returns), and every later
            // attempt - including the watchdog's - queues behind this one, so
            // an unbounded wait left the connection stuck on "Reconnecting"
            // until the app was killed.
            await self.waitBounded(for: previousStart, timeout: .seconds(20), what: "previous session start")
            let stopTask = Task<Void, Never> {
                if let previousSession { await previousSession.stop() }
            }
            await self.waitBounded(for: stopTask, timeout: .seconds(8), what: "previous session stop")
            // A newer attempt cancels this one; the bounded waits above don't
            // observe that, so check before building a session that would
            // run alongside the newer attempt's.
            guard !Task.isCancelled, self.wantsConnection else { return }

            let transport = await self.makeTransport()
            guard !Task.isCancelled, self.wantsConnection else { return }
            let newSession = MeshCoreSession(transport: transport)
            self.sessionEnded = false
            self.traceID = String(UUID().uuidString.prefix(8))
            self.startedAt = .now
            self.trace("start retry=\(reconnectingAttempt ?? 0)")
            self.batteryInfo = nil
            self.batteryObservedAt = nil
            self.session = newSession
            self.deviceInfo = nil
            self.onNewSession?(newSession)

            // Subscribe here, before start(), so the stream's replayed first
            // value is always the fresh session's initial `.disconnected`.
            // That one replay is not a link loss (acting on it scheduled a
            // reconnect timer that later tore down the healthy session);
            // every later `.disconnected` is real, including one that
            // happens before the session ever reports `.connected`.
            let states = await newSession.connectionState
            guard !Task.isCancelled, self.session === newSession else { return }
            self.stateTask = Task { [weak self] in
                var isReplay = true
                for await newState in states {
                    defer { isReplay = false }
                    if isReplay, case .disconnected = newState { continue }
                    self?.handle(newState, from: newSession)
                }
            }

            self.handshakePending = true
            self.connectedHeldDuringHandshake = false
            var stage = "transport/appStart"
            do {
                try await newSession.start(reconnectingAttempt: reconnectingAttempt)
                guard !Task.isCancelled, self.session === newSession else { return }
                guard !self.sessionEnded else { return }
                self.trace("appStart answered")
                self.releaseHeldConnection(from: newSession)
                let identity = await newSession.currentSelfInfo
                guard !Task.isCancelled, self.session === newSession, !self.sessionEnded else { return }
                self.selfInfo = identity
                if let selfInfo = self.selfInfo {
                    self.onSelfInfoUpdated?(selfInfo)
                }
                stage = "deviceQuery"
                let info = try await newSession.queryDevice()
                guard !Task.isCancelled, self.session === newSession, !self.sessionEnded else { return }
                self.deviceInfo = info
                let battery = try? await newSession.getBattery()
                guard !Task.isCancelled, self.session === newSession, !self.sessionEnded else { return }
                self.batteryInfo = battery
                self.batteryObservedAt = battery == nil ? nil : .now
                self.lastError = nil
            } catch {
                guard !Task.isCancelled, self.session === newSession else { return }
                // start() failed (its .failed state drives the retry), or
                // queryDevice did after a good handshake; either way nothing
                // is held any more.
                self.handshakePending = false
                self.connectedHeldDuringHandshake = false
                self.trace("failure stage=\(stage) type=\(type(of: error)) code=\((error as NSError).code)")
                // A cancelled attempt (disconnecting, or a newer connect
                // replacing this one) isn't a failure to show. Anything else
                // is shown in words; the log above keeps the raw error.
                self.lastError = error.isCancellation ? nil : error.userSentence
                self.needsPairingRecovery = Self.isPairingRecoveryError(error)
                // connectionState's .failed case (observed by stateTask above)
                // is what actually drives the reconnect loop; this just
                // surfaces the error for UI.
            }
        }
    }

    /// Waits for `task` to finish, but no longer than `timeout`. A plain
    /// `await task.value` can't be cancelled or timed out, so this races it
    /// against a sleep and stops waiting (leaving `task` running) if the sleep
    /// wins. The timer is cancelled as soon as the race is decided; the
    /// waiter lives only as long as `task` does.
    private func waitBounded(for task: Task<Void, Never>?, timeout: Duration, what: String) async {
        guard let task else { return }
        let gate = WaitGate()
        let waiter = Task { await task.value; gate.fire() }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            if gate.fire() {
                bleLog("DeviceConnection[\(displayName)] gave up waiting for \(what) after \(timeout)")
            }
        }
        await withCheckedContinuation { gate.install($0) }
        timer.cancel()
        waiter.cancel()
    }

    func updateContactSync(for source: MeshCoreSession, loaded: Int?, total: Int?) {
        guard session === source else { return }
        syncProgress.isSyncingContacts = loaded != nil
        syncProgress.contactsLoaded = loaded ?? 0
        syncProgress.contactsTotal = total
    }

    func updateMessageSync(for source: MeshCoreSession, loaded: Int?) {
        guard session === source else { return }
        syncProgress.isSyncingMessages = loaded != nil
        syncProgress.messagesLoaded = loaded ?? 0
    }

    /// The node answered appStart: report the `.connected` held while
    /// waiting, if the state stream has delivered it already. If it hasn't,
    /// it passes straight through when it arrives.
    private func releaseHeldConnection(from session: MeshCoreSession) {
        handshakePending = false
        guard connectedHeldDuringHandshake else { return }
        connectedHeldDuringHandshake = false
        handle(.connected, from: session)
    }

    private func handle(_ newState: ConnectionState, from session: MeshCoreSession) {
        // Ignore updates from a session we've since superseded or torn down.
        guard self.session === session else { return }
        guard !sessionEnded else {
            trace("ignored late state after terminal event")
            return
        }
        switch newState {
        case .failed, .disconnected:
            sessionEnded = true
            trace("ended handshakePending=\(handshakePending)")
        default: break
        }
        if handshakePending, case .connected = newState {
            trace("link open, waiting for appStart")
            connectedHeldDuringHandshake = true
            return
        }
        bleLog("DeviceConnection[\(displayName)] state -> \(newState) (attempt \(reconnectAttempt))")
        state = newState
        switch newState {
        case .connected, .failed, .disconnected:
            attemptInFlight = false
        case .connecting, .reconnecting:
            break
        }
        onConnectionStateChanged?(self, newState)
        switch newState {
        case let .failed(error):
            // The attempt just resolved (however badly) — proof it was
            // never actually hung, so the watchdog scheduled for it in
            // startSession() no longer applies. Without this, a watchdog
            // from an attempt that failed quickly could still fire later,
            // mid-way through the *next* attempt's deliberately long
            // backoff wait (same `.reconnecting` state, no way to tell
            // them apart by state alone) and force a premature retry,
            // defeating the backoff entirely.
            attemptWatchdogTask?.cancel()
            needsPairingRecovery = Self.isPairingRecoveryError(error)
            if needsPairingRecovery {
                return
            }
            fallthrough
        case .disconnected:
            attemptWatchdogTask?.cancel()
            guard wantsConnection else { return }
            // Scheduled once per outage, not per failed retry, so retries
            // don't keep pushing the reminder back.
            if !connectionLostReminderScheduled {
                connectionLostReminderScheduled = true
                NotificationManager.shared.scheduleConnectionLostReminder(deviceProfileID: profileID, deviceName: displayName)
            }
            scheduleReconnect()
        case .connected:
            // The OS can retain a reminder across process death. A new
            // connection has no in-memory record of that older request.
            connectionLostReminderScheduled = false
            NotificationManager.shared.cancelConnectionLostReminder(deviceProfileID: profileID)
            attemptWatchdogTask?.cancel()
            // A backoff timer from an earlier failure must not fire later and
            // restart this healthy session.
            reconnectTask?.cancel()
            needsPairingRecovery = false
            reconnectAttempt = 0
        case .connecting, .reconnecting:
            break
        }
    }

    static func isPairingRecoveryError(_ error: Error) -> Bool {
        // `BLECentralError.connectFailed(Error?)` wraps whatever
        // CoreBluetooth actually gave `didFailToConnect` — unwrap it and
        // check THAT, rather than treating every `connectFailed` as a
        // pairing failure. `BLECentralError` has no custom NSError
        // conformance, so Swift's default bridging codes it by case
        // declaration order — `connectFailed` happens to land on code 1 —
        // and a now-removed string check for "BLECentralError error 1"
        // matched that generic bridged description directly. That made
        // this fire for ANY ordinary connect failure (dropped out of
        // range, temporarily busy, etc.), not just a real "peer removed
        // pairing information" error — confirmed live: the "Pairing
        // recovery needed" banner showed on every disconnect, auto-
        // reconnect never ran because of it (this branch intentionally
        // skips scheduleReconnect(), since blindly retrying a real pairing
        // failure is pointless), and tapping Retry Connection worked fine
        // because the node was never actually unpaired.
        if case let BLECentralError.connectFailed(.some(underlying)) = error {
            return isPairingRecoveryError(underlying)
        }
        let nsError = error as NSError
        if nsError.domain == "CBErrorDomain", nsError.code == 14 {
            return true
        }
        if let root = nsError.userInfo[NSUnderlyingErrorKey] as? Error,
           (root as NSError).domain == "CBErrorDomain",
           (root as NSError).code == 14 {
            return true
        }
        let lower = "\(error)".lowercased()
        if lower.contains("peer removed pairing information") {
            return true
        }
        if lower.contains("code=14") {
            return true
        }
        return false
    }

    /// 1s, 2s, 4s, 8s, 16s, 32s, 64s, 128s, 256s, then capped at
    /// `maxSeconds`. `attempt` counts from 1.
    static func backoffSeconds(attempt: Int, maxSeconds: Int64) -> Int64 {
        let exponent = min(max(attempt, 1) - 1, 9)
        return min(maxSeconds, baseBackoff.components.seconds << exponent)
    }

    private func scheduleReconnect() {
        // Never leave two backoff timers racing; the older one would still
        // fire and cancel whatever attempt the newer one started.
        reconnectTask?.cancel()
        reconnectAttempt += 1
        let storedMax = UserDefaults.standard.integer(forKey: "maxReconnectIntervalSeconds")
        let maxSeconds: Int64 = storedMax > 0 ? Int64(storedMax) : 300
        let backoff = Duration.seconds(Self.backoffSeconds(attempt: reconnectAttempt, maxSeconds: maxSeconds))
        let attempt = reconnectAttempt
        trace("retry=\(attempt) delay=\(backoff)")
        // `.reconnecting` otherwise only exists while a fresh session is
        // actively attempting to connect (a ~15s window at most, per the
        // BLE connect timeout) — the vastly longer wait *between* attempts
        // (up to maxSeconds) had no active session at all to report any
        // state, so it just sat showing the stale "Disconnected"/"Connection
        // failed" from the last failed attempt with no visible sign a retry
        // was even scheduled. Reported live: a powered-off node looked
        // like it had simply given up, when it was actually still retrying
        // on a growing backoff the whole time. Set this explicitly for the
        // whole wait, not just the brief active-attempt window.
        state = .reconnecting(attempt: attempt)
        onConnectionStateChanged?(self, state)
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: backoff)
            guard let self, !Task.isCancelled, self.wantsConnection else { return }
            self.startSession(reconnectingAttempt: attempt)
        }
    }
}
