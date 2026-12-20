//
//  MQTTClient.swift
//  SwiftMesh
//
//  A minimal MQTT 3.1.1 client: CONNECT, PUBLISH (QoS 0), PINGREQ/PINGRESP,
//  DISCONNECT — enough to publish retained status/telemetry to a broker —
//  plus QoS 0 SUBSCRIBE for one read-only use: Map Options › Show Mesh-Wide
//  Traffic (MeshWideTrafficService), which draws packets other observers
//  heard. Nothing received is ever sent into the mesh or acted on as a
//  command; incoming messages only reach `incomingMessages`. No third-party MQTT library exists as a vendored/SPM dependency
//  in this project, and the wire format for this subset is small enough
//  (fixed header + remaining-length varint + CONNECT/PUBLISH payloads) to
//  implement directly against the OASIS MQTT 3.1.1 spec rather than pull in
//  a new dependency for it.
//
//  Two transports share that same packet encoding: raw TCP (`.tcp`, via
//  Network.framework — the original Home Assistant bridge's transport) and
//  MQTT-over-WebSocket (`.webSocket(path:)`, via URLSessionWebSocketTask —
//  needed for the public MeshCore MQTT brokers (LetsMesh and friends), which
//  only accept WebSocket connections). Both are byte streams underneath, so
//  `send`/`receivePacket`/`receiveExactly` dispatch on a small `Stream` enum
//  instead of duplicating the CONNECT/PUBLISH/ping plumbing per transport.
//

import Foundation
import Network

actor MQTTClient {
    struct Diagnostics: Sendable { var oversizedPackets = 0; var malformedPackets = 0; var textFramesObserved = 0 }
    private var diagnosticsState = Diagnostics()
    func diagnostics() -> Diagnostics { diagnosticsState }

    enum ClientError: LocalizedError {
        case notConnected
        case malformedLength, oversizedPacket(Int)
        case connectionFailed(String)
        case connackRejected(UInt8)
        case encodingFailed

        var errorDescription: String? {
            switch self {
            case .malformedLength: "malformed remaining length"
            case let .oversizedPacket(size): "broker sent an oversized packet (\(size) bytes)"
            case .notConnected: String(localized: "Not connected to the broker")
            case let .connectionFailed(reason): reason
            case let .connackRejected(code):
                switch code {
                case 1: String(localized: "The broker doesn't support this MQTT version")
                case 2: String(localized: "The broker rejected the client identifier")
                case 3: String(localized: "The broker is unavailable")
                case 4: String(localized: "Bad username or password")
                case 5: String(localized: "Not authorized")
                default: String(localized: "The broker refused the connection (code \(code))")
                }
            case .encodingFailed: String(localized: "Couldn't encode the MQTT message")
            }
        }
    }

    enum Transport {
        case tcp
        case webSocket(path: String)
    }

    /// A Last Will the broker publishes for us if the connection drops
    /// without a DISCONNECT (QoS 0).
    struct Will: Sendable {
        let topic: String
        let payload: String
        let retain: Bool
    }

    private enum Stream: Sendable {
        case tcp(NWConnection)
        case webSocket(WebSocketByteStream)

        func cancel() {
            switch self {
            case let .tcp(connection): connection.cancel()
            case let .webSocket(stream): stream.close()
            }
        }
    }

    /// A message the broker delivered for a subscription.
    struct Message: Sendable {
        let topic: String
        let payload: Data
    }

    private var stream: Stream?
    private var isConnected = false
    private var nextPacketID: UInt16 = 1
    private var pendingSubscriptions: [UInt16: CheckedContinuation<Bool, Error>] = [:]
    private var messageContinuation: AsyncStream<Message>.Continuation?

    /// Messages for this client's subscriptions, in arrival order. Ends
    /// when the connection does.
    func incomingMessages() -> AsyncStream<Message> {
        let (stream, continuation) = AsyncStream<Message>.makeStream(bufferingPolicy: .bufferingNewest(500))
        messageContinuation?.finish()
        messageContinuation = continuation
        return stream
    }

    /// Subscribes at QoS 0. True if the broker granted it, false if it
    /// refused (SUBACK 0x80) — a broker may only let a client read what
    /// its account is allowed to.
    func subscribe(topic: String) async throws -> Bool {
        guard isConnected, let stream else { throw ClientError.notConnected }
        let packetID = nextPacketID
        nextPacketID = nextPacketID == .max ? 1 : nextPacketID + 1
        let packet = try Self.makeSubscribePacket(packetID: packetID, topic: topic)
        return try await withCheckedThrowingContinuation { continuation in
            pendingSubscriptions[packetID] = continuation
            Task {
                do {
                    try await Self.send(packet, over: stream)
                } catch {
                    self.failSubscription(packetID, error)
                }
            }
        }
    }

    private func failSubscription(_ packetID: UInt16, _ error: Error) {
        pendingSubscriptions.removeValue(forKey: packetID)?.resume(throwing: error)
    }

    /// Routes one packet from the broker: SUBACKs to their waiting
    /// `subscribe`, PUBLISHes to `incomingMessages`, anything else ignored.
    private func handleIncoming(_ packet: Data) {
        guard let first = packet.first else { return }
        switch first & 0xF0 {
        case 0x90:
            guard let ack = Self.parseSubAck(packet) else { return }
            pendingSubscriptions.removeValue(forKey: ack.packetID)?.resume(returning: ack.granted)
        case 0x30:
            if let message = Self.parsePublish(packet) { messageContinuation?.yield(message) }
        default:
            break
        }
    }
    private var pingTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?

    /// Opens a connection (raw TCP or MQTT-over-WebSocket, per `transport`)
    /// and performs the MQTT CONNECT/CONNACK handshake. Throws if the broker
    /// is unreachable or rejects the handshake (bad credentials, unsupported
    /// protocol level).
    func connect(
        host: String,
        port: UInt16,
        useTLS: Bool,
        transport: Transport = .tcp,
        clientID: String,
        username: String?,
        password: String?,
        keepAliveSeconds: UInt16,
        will: Will? = nil
    ) async throws {
        await disconnect()

        let newStream: Stream
        switch transport {
        case .tcp:
            newStream = .tcp(NWConnection(
                host: NWEndpoint.Host(host),
                port: NWEndpoint.Port(rawValue: port) ?? 1883,
                using: useTLS ? .tls : .tcp
            ))
        case let .webSocket(path):
            let strict = UserDefaults.standard.bool(forKey: "mqttStrictWSFrames")
            let streamObj = WebSocketByteStream(host: host, port: port, path: path, useTLS: useTLS, strictBinaryFrames: strict, onTextFrame: { [weak self] in Task { await self?.incrementTextFrame() } })
            newStream = .webSocket(streamObj)
        }
        stream = newStream

        do {
            // The whole connect + CONNECT/CONNACK handshake races one
            // deadline. Without it, a broker that was simply down hung the
            // bridge's publish loop forever: Network.framework reports
            // ECONNREFUSED as `.waiting(error)` (not `.failed`), which the
            // state handler used to ignore, so the continuation never
            // resumed — the same failure mode applies to a WebSocket
            // handshake that never completes. Cancelling the stream on
            // timeout is what actually enforces the deadline: none of the
            // awaits inside the operation respond to task cancellation, and
            // a task group always waits for every child before returning.
            try await Self.withDeadline(Self.connectTimeout, onTimeout: { newStream.cancel() }) {
                try await Self.open(newStream)

                let connectPacket = try Self.makeConnectPacket(
                    clientID: clientID,
                    username: username,
                    password: password,
                    keepAliveSeconds: keepAliveSeconds,
                    will: will
                )
                try await Self.send(connectPacket, over: newStream)

                let connack = try await self.receivePacket(from: newStream)
                guard connack.count >= 4, connack[0] & 0xF0 == 0x20 else {
                    throw ClientError.connectionFailed("unexpected reply to CONNECT")
                }
                let returnCode = connack[3]
                guard returnCode == 0 else {
                    throw ClientError.connackRejected(returnCode)
                }
            }
        } catch {
            // Every failure path used to leave the half-open connection
            // alive until the next connect() call. `stream` is still
            // exactly `newStream` here — nothing else can have mutated it
            // during this actor-isolated call.
            newStream.cancel()
            stream = nil
            throw error
        }

        isConnected = true
        startPingLoop(interval: max(5, Int(keepAliveSeconds) / 2))
        startReceiveLoop(over: newStream)
    }

    /// Opens the underlying transport (TCP connect, or WebSocket handshake)
    /// without yet sending any MQTT bytes.
    private static func open(_ stream: Stream) async throws {
        switch stream {
        case let .tcp(connection):
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let box = ResumeOnceBox(continuation)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        box.resume()
                    case let .failed(error):
                        box.resume(throwing: ClientError.connectionFailed(error.localizedDescription))
                    case let .waiting(error):
                        // A connection that is "waiting" during the initial
                        // attempt is one that couldn't be made (refused,
                        // unreachable host, no route). Fail fast and let the
                        // caller's retry loop handle it.
                        box.resume(throwing: ClientError.connectionFailed(error.localizedDescription))
                    case .cancelled:
                        box.resume(throwing: ClientError.connectionFailed("cancelled"))
                    default:
                        break
                    }
                }
                connection.start(queue: .global(qos: .utility))
            }
        case let .webSocket(webSocketStream):
            try await webSocketStream.open()
        }
    }

    /// Overall budget for `connect()` — TCP/TLS setup plus the MQTT handshake.
    static let connectTimeout: Duration = .seconds(15)

    /// `onTimeout` must make `operation` finish (typically by closing the
    /// connection it's blocked on). Throwing from the timeout child alone
    /// isn't enough: the group still awaits the operation child before it
    /// can return, so an operation that ignores cancellation would hang
    /// past the deadline indefinitely.
    private static func withDeadline<T: Sendable>(
        _ timeout: Duration,
        onTimeout: @escaping @Sendable () -> Void,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: timeout)
                onTimeout()
                throw ClientError.connectionFailed("timed out after \(timeout)")
            }
            guard let result = try await group.next() else {
                throw ClientError.connectionFailed("timed out after \(timeout)")
            }
            group.cancelAll()
            return result
        }
    }

    /// Publishes a UTF-8 string payload. QoS 0 only (fire-and-forget) — this
    /// is telemetry, not a delivery-guaranteed channel, and adding QoS 1/2
    /// would mean tracking packet identifiers and retransmission for no
    /// real benefit here.
    func publish(topic: String, payload: String, retain: Bool) async throws {
        guard isConnected, let stream else { throw ClientError.notConnected }
        let packet = try Self.makePublishPacket(topic: topic, payload: payload, retain: retain)
        try await Self.send(packet, over: stream)
    }

    func disconnect() async {
        pingTask?.cancel()
        pingTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        if isConnected, let stream {
            try? await Self.send(Data([0xE0, 0x00]), over: stream)
        }
        stream?.cancel()
        stream = nil
        isConnected = false
        endSubscriptions()
    }

    private func endSubscriptions() {
        for continuation in pendingSubscriptions.values {
            continuation.resume(throwing: ClientError.notConnected)
        }
        pendingSubscriptions.removeAll()
        messageContinuation?.finish()
        messageContinuation = nil
    }

    private func startPingLoop(interval: Int) {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard let self, !Task.isCancelled else { return }
                await self.sendPing()
            }
        }
    }

    private func sendPing() async {
        guard isConnected, let stream else { return }
        try? await Self.send(Data([0xC0, 0x00]), over: stream)
    }

    /// Reads everything the broker sends after the handshake. PINGRESP and
    /// the like are dropped; SUBACK and PUBLISH go to `handleIncoming`. The
    /// socket must be read either way, or a TCP-level stall can eventually
    /// back up the connection.
    private func startReceiveLoop(over stream: Stream) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    let packet = try await self.receivePacket(from: stream)
                    await self.handleIncoming(packet)
                } catch {
                    await self.handleReceiveFailure()
                    return
                }
            }
        }
    }

    private func handleReceiveFailure() {
        isConnected = false
        endSubscriptions()
    }

    private func readPacketInstance(_ read: @Sendable (Int) async throws -> Data) async throws -> Data {
        do {
            return try await Self.readPacket(read)
        } catch {
            switch error {
            case ClientError.malformedLength: diagnosticsState.malformedPackets += 1
            case ClientError.oversizedPacket: diagnosticsState.oversizedPackets += 1
            default: break
            }
            throw error
        }
    }

    private func receivePacket(from stream: Stream) async throws -> Data {
        try await readPacketInstance { count in try await Self.receiveExactly(count, from: stream) }
    }

    private static func send(_ data: Data, over stream: Stream) async throws {
        switch stream {
        case let .tcp(connection):
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: ClientError.connectionFailed(error.localizedDescription))
                    } else {
                        continuation.resume()
                    }
                })
            }
        case let .webSocket(webSocketStream):
            try await webSocketStream.send(data)
        }
    }

    /// Reads one full MQTT packet: a one-byte fixed header, a variable-byte
    /// remaining-length field (1-4 bytes per the spec), then that many
    /// payload bytes. Returns the whole packet (header included) so the
    /// caller can inspect the fixed header's packet type.
    /// This client only ever expects CONNACK, PINGRESP and the odd small
    /// broker packet; it never subscribes. A cap far above those but far
    /// below "buffer whatever the broker claims" stops a hostile or
    /// compromised broker from making the app allocate gigabytes.
    static let maxIncomingPacketBytes = 64 * 1024

    static func readPacket(_ read: @Sendable (Int) async throws -> Data) async throws -> Data {
        let header = try await read(1)
        var remainingLength = 0
        var multiplier = 1
        var lengthBytes: [UInt8] = []
        while true {
            let byte = try await read(1).first ?? 0
            lengthBytes.append(byte)
            remainingLength += Int(byte & 0x7F) * multiplier
            if byte & 0x80 == 0 { break }
            // MQTT 3.1.1 §2.2.3: at most four length bytes. The old check ran
            // after appending a fifth, so a fifth byte without the
            // continuation bit was accepted (lengths up to ~34 GB).
            guard lengthBytes.count < 4 else {
                throw ClientError.malformedLength
            }
            multiplier *= 128
        }
        guard remainingLength <= maxIncomingPacketBytes else {
            throw ClientError.oversizedPacket(remainingLength)
        }
        let payload = remainingLength > 0 ? try await read(remainingLength) : Data()
        return header + Data(lengthBytes) + payload
    }

    private func incrementTextFrame() { diagnosticsState.textFramesObserved += 1 }

    private static func receiveExactly(_ count: Int, from stream: Stream) async throws -> Data {
        switch stream {
        case let .tcp(connection):
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, isComplete, error in
                    if let error {
                        continuation.resume(throwing: ClientError.connectionFailed(error.localizedDescription))
                    } else if let data, data.count == count {
                        continuation.resume(returning: data)
                    } else if isComplete {
                        continuation.resume(throwing: ClientError.connectionFailed("connection closed"))
                    } else {
                        continuation.resume(throwing: ClientError.connectionFailed("short read"))
                    }
                }
            }
        case let .webSocket(webSocketStream):
            return try await webSocketStream.receiveExactly(count)
        }
    }

    // MARK: - Packet encoding

    static func encodeRemainingLength(_ length: Int) -> Data {
        var length = length
        var bytes: [UInt8] = []
        repeat {
            var byte = UInt8(length % 128)
            length /= 128
            if length > 0 { byte |= 0x80 }
            bytes.append(byte)
        } while length > 0
        return Data(bytes)
    }

    static func encodeString(_ string: String) throws -> Data {
        guard let utf8 = string.data(using: .utf8), utf8.count <= UInt16.max else {
            throw ClientError.encodingFailed
        }
        var data = Data()
        var length = UInt16(utf8.count).bigEndian
        withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
        data.append(utf8)
        return data
    }

    static func makeConnectPacket(
        clientID: String,
        username: String?,
        password: String?,
        keepAliveSeconds: UInt16,
        will: Will? = nil
    ) throws -> Data {
        var variableHeader = Data()
        variableHeader.append(try encodeString("MQTT"))
        variableHeader.append(0x04) // protocol level: MQTT 3.1.1

        var flags: UInt8 = 0x02 // clean session
        // MQTT 3.1.1 §3.1.2.9: the password flag may only be set when the
        // user-name flag is set. A password with no username is encoded as
        // anonymous rather than producing a malformed CONNECT the broker
        // is required to reject.
        let password = username == nil ? nil : password
        if username != nil { flags |= 0x80 }
        if password != nil { flags |= 0x40 }
        if let will {
            flags |= 0x04 // will flag, QoS 0
            if will.retain { flags |= 0x20 }
        }
        variableHeader.append(flags)

        var keepAlive = keepAliveSeconds.bigEndian
        withUnsafeBytes(of: &keepAlive) { variableHeader.append(contentsOf: $0) }

        var payload = Data()
        payload.append(try encodeString(clientID))
        if let will {
            payload.append(try encodeString(will.topic))
            payload.append(try encodeString(will.payload))
        }
        if let username { payload.append(try encodeString(username)) }
        if let password { payload.append(try encodeString(password)) }

        let remaining = variableHeader.count + payload.count
        var packet = Data([0x10])
        packet.append(encodeRemainingLength(remaining))
        packet.append(variableHeader)
        packet.append(payload)
        return packet
    }

    static func makeSubscribePacket(packetID: UInt16, topic: String) throws -> Data {
        var body = Data([UInt8(packetID >> 8), UInt8(packetID & 0xFF)])
        body.append(try encodeString(topic))
        body.append(0x00) // requested QoS 0
        return Data([0x82]) + encodeRemainingLength(body.count) + body
    }

    /// (packet ID, granted) from a SUBACK, or nil if malformed.
    static func parseSubAck(_ packet: Data) -> (packetID: UInt16, granted: Bool)? {
        let bytes = [UInt8](packet)
        guard let body = bodyStart(bytes), bytes.count >= body + 3 else { return nil }
        let packetID = UInt16(bytes[body]) << 8 | UInt16(bytes[body + 1])
        return (packetID, bytes[body + 2] != 0x80)
    }

    /// Topic and payload of a PUBLISH (any QoS), or nil if malformed.
    static func parsePublish(_ packet: Data) -> Message? {
        let bytes = [UInt8](packet)
        guard let first = bytes.first, let body = bodyStart(bytes), bytes.count >= body + 2 else { return nil }
        let topicLength = Int(bytes[body]) << 8 | Int(bytes[body + 1])
        var index = body + 2 + topicLength
        guard bytes.count >= index,
              let topic = String(bytes: bytes[(body + 2)..<index], encoding: .utf8) else { return nil }
        if (first >> 1) & 0x03 > 0 { index += 2 } // packet identifier for QoS 1/2
        guard bytes.count >= index else { return nil }
        return Message(topic: topic, payload: Data(bytes[index...]))
    }

    /// Index just past the fixed header (type byte + remaining length).
    private static func bodyStart(_ bytes: [UInt8]) -> Int? {
        var index = 1
        while index < bytes.count, index <= 4 {
            if bytes[index] & 0x80 == 0 { return index + 1 }
            index += 1
        }
        return nil
    }

    static func makePublishPacket(topic: String, payload: String, retain: Bool) throws -> Data {
        var variableHeader = try encodeString(topic)
        // No packet identifier: QoS 0 publishes omit it entirely per spec.
        guard let payloadData = payload.data(using: .utf8) else { throw ClientError.encodingFailed }

        let remaining = variableHeader.count + payloadData.count
        var fixedHeaderByte: UInt8 = 0x30 // PUBLISH, QoS 0
        if retain { fixedHeaderByte |= 0x01 }

        var packet = Data([fixedHeaderByte])
        packet.append(encodeRemainingLength(remaining))
        variableHeader.append(payloadData)
        packet.append(variableHeader)
        return packet
    }
}

/// `NWConnection.stateUpdateHandler` can fire from any queue and, in
/// principle, more than once around the `.ready` transition — a plain
/// captured `var` isn't Sendable under Swift 6 strict concurrency, and
/// resuming a `CheckedContinuation` twice is a runtime crash regardless.
/// This box makes "resume exactly once" an explicit, lock-protected
/// invariant instead of relying on the call site to get both right.
private final class ResumeOnceBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(throwing: error)
    }
}

private extension ResumeOnceBox where T == Void {
    func resume() {
        resume(returning: ())
    }
}

/// MQTT-over-WebSocket byte transport: wraps `URLSessionWebSocketTask` behind
/// the same `send`/`receiveExactly` shape `NWConnection` already offers, so
/// `MQTTClient`'s packet framing (fixed header + remaining-length + payload)
/// can read arbitrary byte counts without caring which transport it's on.
///
/// Each MQTT packet is sent as exactly one WebSocket binary frame (the
/// convention MQTT-over-WS clients use), but incoming frames aren't
/// guaranteed to align with MQTT packet boundaries, so received frames are
/// appended to `readBuffer` and `receiveExactly` slices off exactly the
/// bytes asked for.
///
/// Thread safety, stated precisely: `send`, `receiveExactly`, and `close`
/// can run concurrently (MQTTClient's static helpers are nonisolated, so its
/// receive loop runs alongside publishes and disconnect). `session` and
/// `task` are therefore immutable, created once in `init`, and
/// URLSessionWebSocketTask itself is thread-safe. The one piece of mutable
/// state, `readBuffer`, is touched only by `receiveExactly`, and MQTTClient
/// only ever has one reader at a time: the CONNACK read during `connect`,
/// then the receive loop, which starts strictly after it.
///
/// The strict-binary-frames setting is injected at creation time from UserDefaults
/// to avoid global mutable state and allow per-connection control of frame handling.
private final class WebSocketByteStream: @unchecked Sendable {
    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private let openDelegate: WebSocketOpenDelegate
    private var readBuffer = Data()
    private let strictBinaryFrames: Bool
    private let onTextFrame: (() -> Void)?

    init(host: String, port: UInt16, path: String, useTLS: Bool, strictBinaryFrames: Bool, onTextFrame: (() -> Void)? = nil) {
        var components = URLComponents()
        components.scheme = useTLS ? "wss" : "ws"
        components.host = host
        components.port = Int(port)
        components.path = path.hasPrefix("/") ? path : "/\(path)"
        let url = components.url ?? URL(string: "wss://invalid.invalid")!
        let delegate = WebSocketOpenDelegate()
        openDelegate = delegate
        session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        task = session.webSocketTask(with: url, protocols: ["mqtt"])
        self.strictBinaryFrames = strictBinaryFrames
        self.onTextFrame = onTextFrame
    }

    func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            openDelegate.waitForOpen(ResumeOnceBox(continuation))
            task.resume()
        }
    }

    func send(_ data: Data) async throws {
        do {
            try await task.send(.data(data))
        } catch {
            throw MQTTClient.ClientError.connectionFailed(error.localizedDescription)
        }
    }

    func receiveExactly(_ count: Int) async throws -> Data {
        while readBuffer.count < count {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                throw MQTTClient.ClientError.connectionFailed(error.localizedDescription)
            }
            switch message {
            case let .data(data):
                readBuffer.append(data)
            case let .string(string):
                onTextFrame?()
                if self.strictBinaryFrames {
                    throw MQTTClient.ClientError.connectionFailed("Received text frame in MQTT WS stream")
                }
                // Diagnostic to help spot misconfigured proxies/brokers that send text frames.
                readBuffer.append(Data(string.utf8))
            @unknown default:
                break
            }
        }
        let result = Data(readBuffer.prefix(count))
        readBuffer.removeFirst(count)
        return result
    }

    /// Idempotent. Also breaks the session's strong reference to its
    /// delegate, which URLSession otherwise holds until invalidated.
    func close() {
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}

/// URLSession delegate callbacks arrive on URLSession's own queue. They only
/// ever resolve the single pending `open()` continuation, guarded by a lock
/// and ResumeOnceBox exactly like the TCP path's `stateUpdateHandler`.
private final class WebSocketOpenDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var pending: ResumeOnceBox<Void>?

    func waitForOpen(_ box: ResumeOnceBox<Void>) {
        lock.lock()
        pending = box
        lock.unlock()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol negotiatedProtocol: String?) {
        finish(error: nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // Completing at all before an open means the handshake failed, even
        // when URLSession reports no error (e.g. the task was cancelled by
        // a timeout via close()).
        finish(error: error ?? MQTTClient.ClientError.connectionFailed("WebSocket closed before opening"))
    }

    private func finish(error: Error?) {
        lock.lock()
        let box = pending
        pending = nil
        lock.unlock()
        guard let box else { return }
        if let clientError = error as? MQTTClient.ClientError {
            box.resume(throwing: clientError)
        } else if let error {
            box.resume(throwing: MQTTClient.ClientError.connectionFailed(error.localizedDescription))
        } else {
            box.resume()
        }
    }
}
