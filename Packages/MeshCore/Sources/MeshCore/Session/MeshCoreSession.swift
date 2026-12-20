import Foundation
import os

/// Main session actor for MeshCore device communication.
///
/// `MeshCoreSession` coordinates all communication with a MeshCore mesh networking device
/// over a transport layer (typically Bluetooth LE). It provides high-level APIs for:
///
/// - **Connection management**: Start and stop device sessions
/// - **Contact discovery**: Query and manage the device's contact list
/// - **Messaging**: Send and receive messages to/from mesh contacts
/// - **Device configuration**: Set device name, coordinates, radio parameters
/// - **Telemetry**: Request sensor data and device statistics
///
/// ## Usage
///
/// ```swift
/// // Create a session with a transport
/// let transport = WiFiTransport()
/// await transport.setConnectionInfo(host: "192.168.1.100", port: 5000)
/// let session = MeshCoreSession(transport: transport)
///
/// // Connect and start the session
/// try await session.start()
///
/// // Get contacts from the device
/// let contacts = try await session.getContacts()
///
/// // Send a message to a contact
/// if let contact = contacts.first {
///     let result = try await session.sendMessage(
///         to: contact.publicKey,
///         text: "Hello from Swift!"
///     )
/// }
///
/// // Stop when done
/// await session.stop()
/// ```
///
/// ## Event Streaming
///
/// Subscribe to device events using the async event stream:
///
/// ```swift
/// Task {
///     for await event in await session.events() {
///         switch event {
///         case .contactMessageReceived(let msg):
///             print("Message: \(msg.text)")
///         case .advertisement(let publicKey):
///             print("Saw advertisement from \(publicKey.hexString)")
///         default:
///             break
///         }
///     }
/// }
/// ```
///
/// ## Thread Safety
///
/// `MeshCoreSession` is an actor, ensuring all operations are serialized and thread-safe.
/// All public methods are async and can be called safely from any context.
///
/// ## Testing
///
/// Inject a custom `Clock` to control timing in tests:
///
/// ```swift
/// let testClock = TestClock()
/// let session = MeshCoreSession(
///     transport: MockTransport(),
///     clock: testClock
/// )
/// ```
public actor MeshCoreSession: MeshCoreSessionProtocol {
  // MARK: - Properties

  let logger = Logger(subsystem: "MeshCore", category: "Session")

  let transport: any MeshTransport
  let configuration: SessionConfiguration
  let clock: any Clock<Duration>
  let dispatcher = EventDispatcher()
  let requestResponseSerializer = RequestResponseSerializer()

  /// Serializes the read-modify-write of the granular "other params" setters. The
  /// inner wire exchanges already serialize on requestResponseSerializer, but a
  /// read-modify-write spans several of them, so without this outer guard two
  /// concurrent setters each write back the full config and silently revert each
  /// other's change. This is a distinct lock from requestResponseSerializer, which
  /// is not reentrant; nesting the two would deadlock.
  let otherParamsSerializer = RequestResponseSerializer()

  // State
  var contactManager = ContactManager()
  var selfInfo: SelfInfo?
  private var cachedTime: Date?

  /// Returns the device's self info after session start.
  ///
  /// This is populated after `start()` completes successfully.
  public var currentSelfInfo: SelfInfo? {
    selfInfo
  }

  /// Returns the last known device time.
  ///
  /// This is updated when the device reports its current time. Returns `nil` if
  /// the time has not been queried. Use ``getTime()`` to explicitly request it.
  public var deviceTime: Date? {
    cachedTime
  }

  private var isRunning = false
  private var acceptingDeliveries = false
  var deliveries: [UUID: MessageDelivery] = [:]

  private func interruptDeliveries() {
    acceptingDeliveries = false
    for delivery in deliveries.values { delivery.waiter?.finish() }
    deliveries.removeAll()
  }

  func beginDelivery() throws -> UUID {
    guard isRunning, acceptingDeliveries else { throw MeshTransportError.notConnected }
    let id = UUID()
    deliveries[id] = MessageDelivery()
    return id
  }

  private var receiveTask: Task<Void, Never>?
  private var autoMessageFetchTask: Task<Void, Never>?
  private var autoMessageDrainTask: Task<Void, Never>?
  private var autoMessageDrainGeneration = UUID()
  private var autoContactRefreshTask: Task<Void, Never>?
  private var isAutoFetchingMessages = false
  private var autoMessageDrainRequested = false
  private var autoContactRefreshRequested = false
  var inFlightGetMessage: Task<MessageResult, Error>?
  var telemetryPushTasks: [Data: Task<Void, Never>] = [:]
  var telemetryRenewalTasks: [Data: Task<Void, Never>] = [:]
  var telemetryLeases: [Data: TelemetrySubscription] = [:]
  var telemetrySubscriptionKeys: [Data: Data] = [:]
  private var telemetryFailureContinuations: [UUID: AsyncStream<TelemetrySubscriptionFailure>.Continuation] = [:]

  // MARK: - Connection State

  private var _connectionState: ConnectionState = .disconnected
  private var connectionStateContinuations: [UUID: AsyncStream<ConnectionState>.Continuation] = [:]

  /// Provides an observable connection state stream for UI binding.
  ///
  /// The stream yields the current state immediately upon subscription,
  /// and then yields subsequent state changes as they occur.
  public var connectionState: AsyncStream<ConnectionState> {
    AsyncStream { continuation in
      let id = UUID()
      // Yield current state immediately. The build closure runs on the actor,
      // so registering synchronously here means no transition can slip in
      // between the first yield and registration.
      continuation.yield(_connectionState)
      connectionStateContinuations[id] = continuation
      continuation.onTermination = { _ in
        Task { await self.removeConnectionStateContinuation(id: id) }
      }
    }
  }

  /// Streams failures from a subscription renewal attempt. The stream is
  /// separate from ordinary telemetry events so a UI can distinguish a
  /// temporary renewal failure from a sensor's pushed data.
  public var telemetrySubscriptionFailures: AsyncStream<TelemetrySubscriptionFailure> {
    AsyncStream { continuation in
      let id = UUID()
      telemetryFailureContinuations[id] = continuation
      continuation.onTermination = { _ in
        Task { await self.removeTelemetryFailureContinuation(id: id) }
      }
    }
  }

  private func removeTelemetryFailureContinuation(id: UUID) {
    telemetryFailureContinuations.removeValue(forKey: id)
  }

  func reportTelemetrySubscriptionFailure(_ failure: TelemetrySubscriptionFailure) {
    for continuation in telemetryFailureContinuations.values {
      continuation.yield(failure)
    }
  }

  private func removeConnectionStateContinuation(id: UUID) {
    connectionStateContinuations.removeValue(forKey: id)
  }

  private func updateConnectionState(_ state: ConnectionState) {
    logger.info("Session connection state -> \(String(describing: state))")
    _connectionState = state
    for continuation in connectionStateContinuations.values {
      continuation.yield(state)
    }
  }

  // MARK: - Lifecycle

  /// Creates a new MeshCore session.
  ///
  /// The session is created in a disconnected state. Call ``start()`` to connect
  /// to the device and begin communication.
  ///
  /// - Parameters:
  ///   - transport: The transport layer for device communication (e.g., ``WiFiTransport``).
  ///   - configuration: Session configuration options. Defaults to ``SessionConfiguration/default``.
  ///   - clock: The clock for timing operations. Defaults to `ContinuousClock` for production use.
  ///            Inject a test clock for deterministic testing of timeouts.
  public init(
    transport: any MeshTransport,
    configuration: SessionConfiguration = .default,
    clock: (any Clock<Duration>)? = nil
  ) {
    self.transport = transport
    self.configuration = configuration
    self.clock = clock ?? ContinuousClock()
  }

  /// Connects to the device and starts the session.
  ///
  /// This method performs the following steps:
  /// 1. Connects via the transport layer
  /// 2. Sends the `appStart` command to initialize communication
  /// 3. Receives device self-info (public key, name, capabilities)
  /// 4. Starts the background receive loop for incoming data
  ///
  /// The session becomes ready for use after this method returns successfully.
  /// Subscribe to events via ``events()`` to receive incoming messages and notifications.
  ///
  /// - Parameter reconnectingAttempt: When non-nil, publishes `.reconnecting(attempt:)`
  ///   instead of `.connecting` before establishing the transport/session.
  /// - Parameter disconnectTransportOnFailure: When `false`, a failed `appStart`
  ///   handshake unwinds the session without disconnecting the transport. Pass
  ///   `false` when the caller does not own the link — e.g. a session rebuild over
  ///   a transport that an OS-level reconnect is still recovering.
  /// - Throws: ``MeshTransportError`` if the transport connection fails.
  ///           ``MeshCoreError/timeout`` if the device doesn't respond to appStart.
  public func start(reconnectingAttempt: Int? = nil, disconnectTransportOnFailure: Bool = true) async throws {
    // Guard against being called multiple times
    if isRunning {
      logger.warning("Session already running - skipping redundant start()")
      return
    }

    logger.info("Starting MeshCore session...")
    if let reconnectingAttempt {
      updateConnectionState(.reconnecting(attempt: max(1, reconnectingAttempt)))
    } else {
      updateConnectionState(.connecting)
    }
    logger.info("Connecting via transport...")
    do {
      try await transport.connect()
    } catch {
      logger.warning("Transport connection failed: \(error.localizedDescription)")
      updateConnectionState(.failed(error as? MeshTransportError ?? .connectionFailed(error.localizedDescription)))
      throw error
    }
    isRunning = true
    acceptingDeliveries = true
    updateConnectionState(.connected)

    // Start receiving data with weak self to prevent retain cycle
    receiveTask = Task { [weak self] in
      guard let self else { return }
      await receiveLoop()
    }

    // Send appstart
    logger.info("Sending appStart command...")
    do {
      selfInfo = try await sendAppStart()
    } catch {
      // Unwind the half-started session so a retry start() runs the full
      // handshake instead of hitting the isRunning guard and no-opping.
      logger.warning("appStart failed: \(error.localizedDescription)")
      interruptDeliveries()
      isRunning = false
      receiveTask?.cancel()
      receiveTask = nil
      if disconnectTransportOnFailure {
        await transport.disconnect()
      }
      updateConnectionState(.failed(error as? MeshTransportError ?? .connectionFailed(error.localizedDescription)))
      throw error
    }
    logger.info("MeshCore session started")
  }

  /// Stops the session and disconnects from the device.
  ///
  /// This method is safe to call multiple times. It cancels all pending operations,
  /// stops the receive loop, and closes the transport connection unless
  /// `disconnectTransport` is `false`.
  ///
  /// After calling this method, the session cannot be reused. Create a new session
  /// to reconnect.
  ///
  /// - Parameter disconnectTransport: When `false`, the transport link is left
  ///   open. Pass `false` when the caller does not own the link — e.g. tearing
  ///   down a superseded session while a newer reconnect cycle (or an OS-level
  ///   pending connect) still rides on the same transport.
  /// Companion text type for signed plain text (`TXT_TYPE_SIGNED_PLAIN`),
  /// the only type that carries a 4-byte author prefix.
  static let signedPlainTextType: UInt8 = 2

  public func stop(disconnectTransport: Bool = true) async {
    interruptDeliveries()
    logger.info("Stopping MeshCore session...")
    // Best-effort unsubscribes, bounded in total. Each one is a LoRa round
    // trip with retries (up to the 40 s default budget), so an unreachable
    // sensor used to hold up stop(), and every reconnect waiting on it, for
    // that long per subscription. The sensor's own subscription expires
    // if the unsubscribe never arrives.
    let subscribedKeys = Array(telemetrySubscriptionKeys.values)
    if !subscribedKeys.isEmpty {
      await Self.waitAtMost(Self.stopUnsubscribeBudget) { [self] in
        for publicKey in subscribedKeys {
          try? await unsubscribeTelemetry(from: publicKey)
        }
      }
    }
    telemetryPushTasks.values.forEach { $0.cancel() }
    telemetryRenewalTasks.values.forEach { $0.cancel() }
    telemetryPushTasks.removeAll()
    telemetryRenewalTasks.removeAll()
    telemetrySubscriptionKeys.removeAll()
    telemetryLeases.removeAll()
    isRunning = false
    stopAutoMessageFetching()
    autoContactRefreshTask?.cancel()
    autoContactRefreshTask = nil
    autoContactRefreshRequested = false
    receiveTask?.cancel()
    await dispatcher.finishAllSubscriptions()
    for continuation in telemetryFailureContinuations.values {
      continuation.finish()
    }
    telemetryFailureContinuations.removeAll()
    if disconnectTransport {
      logger.info("Disconnecting transport...")
      await transport.disconnect()
    }
    updateConnectionState(.disconnected)
    logger.info("MeshCore session stopped")
  }

  /// Total time `stop()` gives telemetry unsubscribes before tearing down.
  static let stopUnsubscribeBudget: Duration = .seconds(3)

  /// Runs `work` in its own task and returns when it finishes or after
  /// `limit`, whichever comes first. The work keeps running past the limit;
  /// unlike a task group, this never waits on work that ignores
  /// cancellation.
  static func waitAtMost(_ limit: Duration, _ work: @escaping @Sendable () async -> Void) async {
    let gate = ResumeOnce()
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      gate.set(continuation)
      Task {
        await work()
        gate.resume()
      }
      Task {
        try? await Task.sleep(for: limit)
        gate.resume()
      }
    }
  }

  // MARK: - Events

  /// Subscribes to all events from the device.
  ///
  /// Each subscriber receives all events independently. Supports bounded buffering of up to 100 events.
  ///
  /// - Returns: An async stream of mesh events that yields ``MeshEvent`` values as they are received.
  public func events() async -> AsyncStream<MeshEvent> {
    await dispatcher.subscribe()
  }

  /// Subscribes to events passing the given filter.
  ///
  /// Prefer this over ``events()`` when the consumer only cares about a
  /// narrow slice of events. The filter is evaluated at dispatch time,
  /// so non-matching events never enter the subscription's 100-slot
  /// bounded buffer (`.bufferingNewest`) — unrelated traffic cannot
  /// evict matching events even if the consumer is slow to drain the stream.
  ///
  /// - Parameter filter: The ``EventFilter`` that determines which events reach the stream.
  /// - Returns: An async stream yielding only events that pass `filter`.
  public func events(filter: EventFilter) async -> AsyncStream<MeshEvent> {
    await dispatcher.subscribe(filter: filter.matches)
  }

  /// Like ``events(filter:)``, but the stream never drops events.
  ///
  /// Use this for events that exist only in the stream, such as messages
  /// delivered by ``startAutoMessageFetching()``: the device queue is
  /// already drained by then, so an event evicted from a bounded buffer is
  /// lost for good. Keep the filter narrow, since a stalled consumer makes
  /// this buffer grow.
  public func reliableEvents(filter: EventFilter) async -> AsyncStream<MeshEvent> {
    await dispatcher.subscribeTracked(filter: filter.matches, bufferingPolicy: .unbounded).stream
  }

  /// Subscribes to all events with an explicit teardown handle.
  ///
  /// Use this when the listener has a bounded lifetime (e.g., a timed scan) and needs the
  /// `for await` loop to exit promptly when the work is done. Pair with ``finishEvents(id:)``.
  ///
  /// - Returns: A tuple of the subscription id (pass to ``finishEvents(id:)``) and the event stream.
  public func eventsTracked() async -> (id: UUID, stream: AsyncStream<MeshEvent>) {
    await dispatcher.subscribeTracked()
  }

  /// Finishes a subscription created via ``eventsTracked()``.
  ///
  /// Causes the corresponding `for await` loop to exit. Safe to call with an unknown id.
  public func finishEvents(id: UUID) async {
    await dispatcher.finishSubscription(id: id)
  }

  // MARK: - Auto Message Fetching

  /// Starts automatic message fetching.
  ///
  /// When enabled, the session automatically fetches pending messages from the
  /// device whenever it receives a `messagesWaiting` notification.
  ///
  /// Call ``stopAutoMessageFetching()`` to disable.
  public func startAutoMessageFetching() async {
    guard !isAutoFetchingMessages else { return }
    isAutoFetchingMessages = true

    // Subscribe before spawning the loop so a messagesWaiting event
    // dispatched right after this method returns cannot be missed.
    //
    // Filtered at dispatch time: an unfiltered subscription shares the
    // 100-slot `.bufferingNewest` buffer with every RX-log entry,
    // advertisement and contact event, and during a busy burst the
    // `messagesWaiting` push can be evicted before this loop reads it. The
    // device only pushes it once per new message, so a dropped push leaves
    // the queued message stranded until something else triggers a fetch.
    let events = await dispatcher.subscribe { event in
      if case .messagesWaiting = event { return true }
      return false
    }
    autoMessageFetchTask = Task { [weak self] in
      guard let self else { return }
      await autoMessageFetchLoop(events: events)
    }

    // One drain right away. A messagesWaiting push that arrived after the
    // caller's own initial drain finished but before this subscription
    // existed would otherwise leave that message queued on the device
    // until the next push or reconnect. An empty queue costs one
    // getMessage round trip.
    requestAutoMessageDrain()
  }

  /// Asks the auto-fetch loop to drain the device's message queue now, as if a
  /// `messagesWaiting` push had arrived. Fetched messages are delivered as
  /// events. No-op unless ``startAutoMessageFetching()`` is active.
  ///
  /// Use this after a period in which pushes could have been missed (for
  /// example, before your event subscription existed): the device sends
  /// `messagesWaiting` only once per new message.
  public func requestMessageDrain() {
    guard isAutoFetchingMessages else { return }
    requestAutoMessageDrain()
  }

  /// Stops automatic message fetching.
  ///
  /// Call this to disable the automatic fetching started by ``startAutoMessageFetching()``.
  public func stopAutoMessageFetching() {
    isAutoFetchingMessages = false
    autoMessageDrainRequested = false
    autoMessageFetchTask?.cancel()
    autoMessageFetchTask = nil
    autoMessageDrainTask?.cancel()
    autoMessageDrainTask = nil
  }

  private func autoMessageFetchLoop(events: AsyncStream<MeshEvent>) async {
    for await event in events {
      guard isAutoFetchingMessages else { break }

      if case .messagesWaiting = event {
        logger.info("messagesWaiting received - requesting drain")
        requestAutoMessageDrain()
      }
    }
    // The stream ending while auto-fetching is still enabled means nothing is
    // listening for pushes any more. Clear the flag so a later
    // startAutoMessageFetching() isn't skipped by its `!isAutoFetchingMessages`
    // guard, and say so — this used to fail silently. A cancelled loop was
    // stopped on purpose by stopAutoMessageFetching(), and by the time it
    // gets here the flag may already belong to a newer start; leave it alone.
    if isAutoFetchingMessages, !Task.isCancelled {
      logger.warning("Auto message fetch loop ended unexpectedly; auto-fetch disabled")
      isAutoFetchingMessages = false
    }
  }

  private func requestAutoMessageDrain() {
    autoMessageDrainRequested = true

    guard autoMessageDrainTask == nil else { return }
    let generation = UUID()
    autoMessageDrainGeneration = generation
    autoMessageDrainTask = Task { [weak self] in
      guard let self else { return }
      await runAutoMessageDrainLoop(generation: generation)
    }
  }

  private func runAutoMessageDrainLoop(generation: UUID) async {
    // Only clear the slot if it still belongs to THIS loop. A drain loop
    // cancelled by stop/startAutoMessageFetching can finish after a newer
    // loop has already been installed; unconditionally nil-ing the slot
    // here let the next `messagesWaiting` spawn a second, concurrent drain.
    defer {
      if autoMessageDrainGeneration == generation {
        autoMessageDrainTask = nil
      }
    }

    // A fetch can fail transiently (timeout on a weak link, device busy). The
    // device only pushes `messagesWaiting` when a NEW message arrives, so
    // giving up on the first error would strand the queued backlog until
    // then. Retry with a short backoff instead, bounded so a persistent
    // failure can't spin forever.
    let maxConsecutiveFailures = MessageFetchRetry.maxConsecutiveFailures
    var consecutiveFailures = 0

    while isAutoFetchingMessages, autoMessageDrainRequested, !Task.isCancelled {
      autoMessageDrainRequested = false

      do {
        var fetched = 0
        while isAutoFetchingMessages, !Task.isCancelled {
          let result = try await getMessage()
          consecutiveFailures = 0
          if case .noMoreMessages = result {
            logger.info("Auto message drain finished: \(fetched) message(s)")
            break
          }
          fetched += 1
          // Was 100ms per message, which dominated the time to clear a large
          // backlog; the request/response round trip already paces the link.
          try await Task.sleep(for: .milliseconds(20))
        }
      } catch is CancellationError {
        return
      } catch {
        consecutiveFailures += 1
        logger.warning("Auto message fetch error (\(consecutiveFailures)/\(maxConsecutiveFailures)): \(error.localizedDescription)")
        guard consecutiveFailures < maxConsecutiveFailures, isRunning else { return }
        autoMessageDrainRequested = true
        try? await Task.sleep(for: MessageFetchRetry.delay(afterFailures: consecutiveFailures))
      }
    }
  }

  private func requestAutoContactRefresh() {
    autoContactRefreshRequested = true

    guard autoContactRefreshTask == nil else { return }
    autoContactRefreshTask = Task { [weak self] in
      guard let self else { return }
      await runAutoContactRefreshLoop()
    }
  }

  private func runAutoContactRefreshLoop() async {
    defer { autoContactRefreshTask = nil }

    while autoContactRefreshRequested, !Task.isCancelled {
      autoContactRefreshRequested = false

      do {
        _ = try await ensureContacts(force: true)
      } catch is CancellationError {
        break
      } catch {
        logger.warning("Auto contact refresh failed: \(error.localizedDescription)")
      }
    }
  }

  // MARK: - Receive Path

  /// The background loop for receiving data from the transport.
  private func receiveLoop() async {
    logger.info("Receive loop started")
    for await data in await transport.receivedData {
      await handleReceivedData(data)
    }
    // Stream ended - transport disconnected
    logger.info("Receive loop ended (stream exhausted)")
    // Publish the loss only when the stream ended unexpectedly. During stop() or a
    // failed-start unwind the session has already published its terminal state
    // (.disconnected or .failed); a late .disconnected here would overwrite it.
    guard isRunning else { return }
    interruptDeliveries()
    await dispatcher.dispatch(.connectionStateChanged(.disconnected))
    updateConnectionState(.disconnected)
    isRunning = false
  }

  /// Handles raw data received from the device.
  ///
  /// Per the MeshCore Companion Radio Protocol, each BLE notification is a complete frame.
  /// No reassembly or buffering is needed - we parse each packet directly.
  private func handleReceivedData(_ data: Data) async {
    guard !data.isEmpty else { return }

    var event = PacketParser.parse(data)

    if case let .parseFailure(_, reason) = event {
      logger.warning("Failed to parse packet: \(data.hexString) - \(reason)")
    } else {
      // Log only the packet code: os.Logger evaluates interpolations at the
      // call site even when debug logging is disabled, and building
      // String(describing:) for every received event was measurable on a
      // busy mesh. Full event contents are observable via the event stream.
      logger.debug("Received packet code \(data[data.startIndex])")
    }

    // Re-parse push status responses with correct layout for room servers
    if case let .statusResponse(response) = event,
       response.layout == .repeater,
       let contact = contactManager.getByKeyPrefix(response.publicKeyPrefix),
       contact.type == .room {
      event = Parsers.StatusResponse.parse(Data(data.dropFirst()), layout: .roomServer)
    }

    // Room Server posts travel over the same companion response code as a
    // direct message. The Room Server contact type is the only reliable
    // discriminator; its post payload carries an extra author-key prefix.
    // The firmware adds those 4 author bytes only for signed text
    // (text type 2). Other text from a room, such as a CLI reply, has no
    // author prefix: re-parsing it ate the first 4 characters, or turned a
    // short reply into a parse failure that left getMessage waiting until
    // its timeout while the dequeued message was lost. A post that still
    // fails to parse as a room post is delivered as the direct message it
    // decoded as, never dropped.
    if case let .contactMessageReceived(message) = event,
       message.textType == Self.signedPlainTextType,
       let contact = contactManager.getByKeyPrefix(message.senderPublicKeyPrefix),
       contact.type == .room {
      let roomEvent = Parsers.RoomMessage.parse(
        Data(data.dropFirst()),
        roomPublicKeyPrefix: message.senderPublicKeyPrefix
      )
      if case .roomMessageReceived = roomEvent {
        event = roomEvent
      } else {
        logger.warning("Room post did not parse as a room message; delivering it as a direct message")
      }
    }

    trackContactChanges(event: event)
    recordMessageAck(event)
    await dispatcher.dispatch(event)
  }

  /// Tracks contact-related changes from received events.
  private func trackContactChanges(event: MeshEvent) {
    // Track contact-related events in ContactManager
    contactManager.trackChanges(from: event)

    // Auto-refresh contacts if enabled and contacts became dirty
    if contactManager.isAutoUpdateEnabled, contactManager.needsRefresh {
      switch event {
      case .advertisement, .pathUpdate, .newContact:
        requestAutoContactRefresh()
      default:
        break
      }
    }

    // Track non-contact state
    switch event {
    case let .currentTime(time):
      cachedTime = time
    case let .selfInfo(info):
      selfInfo = info
    default:
      break
    }
  }

  // MARK: - Test Support

  /// Dispatches an event directly to subscribers, bypassing the transport and parser.
  ///
  /// For tests only — use to verify subscriber behavior without crafting wire bytes.
  func dispatchForTesting(_ event: MeshEvent) async {
    recordMessageAck(event)
    await dispatcher.dispatch(event)
  }

  /// Seeds `selfInfo` for tests so callers that depend on
  /// ``currentSelfInfo`` (e.g. ACK precompute) can run without simulating
  /// an `APP_START` round-trip.
  func installSelfInfoForTest(_ info: SelfInfo) {
    selfInfo = info
  }

  /// Returns the dispatcher's active subscription count. For tests only.
  ///
  /// Integration tests use this to synchronize with a listener task's
  /// subscribe call before dispatching events, avoiding the dispatch-vs-subscribe race.
  var subscriberCountForTest: Int {
    get async { await dispatcher.subscriberCountForTest }
  }
}

// MARK: - Session Role Conformances

/// The role methods are witnessed by the existing implementations in the
/// `MeshCoreSession+*` extension files; no additional members are needed.
extension MeshCoreSession: ConfigurationSessionOps, AdvertisingSessionOps,
  DiagnosticsSessionOps, RemoteAccessSessionOps {}

/// Resumes a continuation exactly once, from whichever caller gets there
/// first.
private final class ResumeOnce: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Void, Never>?
  private var resumed = false

  func set(_ continuation: CheckedContinuation<Void, Never>) {
    lock.lock()
    if resumed {
      lock.unlock()
      continuation.resume()
      return
    }
    self.continuation = continuation
    lock.unlock()
  }

  func resume() {
    lock.lock()
    resumed = true
    let pending = continuation
    continuation = nil
    lock.unlock()
    pending?.resume()
  }
}
