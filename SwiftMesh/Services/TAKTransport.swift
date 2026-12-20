//
//  TAKTransport.swift
//  SwiftMesh
//
//  Network delivery for CoT events (see CoTEvent) to ATAK/WinTAK or a TAK
//  Server, matching the two transports real TAK deployments actually use:
//
//  - UDP broadcast/multicast on the local network — ATAK's default "SA
//    Multicast" (239.2.3.1:6969) works with zero server setup; any ATAK on
//    the same LAN just picks up CoT sent to that group. A plain UDP send to
//    a multicast address works without explicitly joining the group (join
//    is only needed to *receive* from one), so this is a fire-and-forget
//    datagram per event, same as a broadcast.
//  - A configured TAK Server (TCP, optionally TLS) — CoT Server "stream"
//    input just wants consecutive well-formed `<event>...</event>` XML
//    documents written to the socket; no extra framing. TAK Server's usual
//    federation auth is mutual-TLS with a client certificate, which this
//    does not implement — only plain TCP or server-authenticated TLS (no
//    client cert) is supported. A server configured to require a client
//    cert will reject this; that's a known, explicit limitation, not a bug.
//

import Foundation
import Network

actor TAKUDPSender {
    enum SenderError: Error { case sendFailed(String) }

    /// Sends one CoT XML document as a single UDP datagram to `host:port`
    /// (ATAK's default SA Multicast group, or any other broadcast/multicast
    /// target). Opens and closes a connection per send — CoT events from
    /// the periodic PLI tick are infrequent enough (every ~30s per device)
    /// that keeping a long-lived UDP "connection" open wouldn't meaningfully
    /// save anything, and this way there's no idle socket state to manage.
    func send(_ xml: String, host: String, port: UInt16) async throws {
        guard let data = xml.data(using: .utf8) else { throw SenderError.sendFailed("non-UTF8 payload") }
        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 6969,
            using: .udp
        )
        defer { connection.cancel() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let box = SendOnceBox(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: data, completion: .contentProcessed { error in
                        if let error {
                            box.resume(throwing: SenderError.sendFailed(error.localizedDescription))
                        } else {
                            box.resume()
                        }
                    })
                case let .failed(error):
                    box.resume(throwing: SenderError.sendFailed(error.localizedDescription))
                case let .waiting(error):
                    box.resume(throwing: SenderError.sendFailed(error.localizedDescription))
                case .cancelled:
                    box.resume(throwing: SenderError.sendFailed("cancelled"))
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .utility))
        }
    }
}

actor TAKServerConnection {
    enum ConnectionError: Error { case sendFailed(String) }

    private var pending: NWConnection?
    private var connection: NWConnection?
    private var host: String?
    private var port: UInt16?
    private var useTLS: Bool = false

    /// Sends one CoT XML document over a persistent TCP (optionally TLS)
    /// connection to a configured TAK Server, reconnecting first if there's
    /// no live connection or the target changed since the last send.
    func send(_ xml: String, host: String, port: UInt16, useTLS: Bool) async throws {
        guard let data = xml.data(using: .utf8) else { throw ConnectionError.sendFailed("non-UTF8 payload") }
        if connection == nil || self.host != host || self.port != port || self.useTLS != useTLS {
            try await connect(host: host, port: port, useTLS: useTLS)
        }
        guard let connection else { throw ConnectionError.sendFailed("not connected") }
        do {
            try await Self.sendBytes(data, over: connection)
        } catch {
            // One retry against a fresh connection — the common failure mode
            // here is a TAK Server that quietly closed an idle TCP
            // connection between two infrequent PLI ticks.
            // A disconnect during the write must not start another connection.
            guard self.connection === connection else { throw error }
            connection.cancel()
            self.connection = nil
            try await connect(host: host, port: port, useTLS: useTLS)
            guard let retried = self.connection else { throw error }
            try await Self.sendBytes(data, over: retried)
        }
    }

    func disconnect() {
        pending?.cancel()
        pending = nil
        connection?.cancel()
        connection = nil
    }

    static let connectTimeout: Duration = .seconds(10)

    private func connect(host: String, port: UInt16, useTLS: Bool) async throws {
        let newConnection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 8087,
            using: useTLS ? .tls : .tcp
        )
        pending?.cancel()
        pending = newConnection
        defer { if pending === newConnection { pending = nil } }
        // Without a deadline, a blackholed host held each connect for the
        // system TCP timeout (~75 s), and every queued send waited behind it.
        // Cancelling the connection is what ends the wait: it drives the
        // state handler to `.cancelled`, which resumes the continuation.
        let timeout = Task {
            try await Task.sleep(for: Self.connectTimeout)
            newConnection.cancel()
        }
        defer { timeout.cancel() }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let box = SendOnceBox(continuation)
                newConnection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        box.resume()
                    case let .failed(error):
                        box.resume(throwing: ConnectionError.sendFailed(error.localizedDescription))
                    case let .waiting(error):
                        box.resume(throwing: ConnectionError.sendFailed(error.localizedDescription))
                    case .cancelled:
                        box.resume(throwing: ConnectionError.sendFailed("timed out or cancelled"))
                    default:
                        break
                    }
                }
                newConnection.start(queue: .global(qos: .utility))
            }
        } catch {
            // A failed connect used to leave the started NWConnection alive,
            // retrying in the background: one leaked socket per send while
            // the server was unreachable.
            newConnection.stateUpdateHandler = nil
            newConnection.cancel()
            throw error
        }
        // Disconnect may have raced a queued ready callback.
        guard pending === newConnection else {
            newConnection.cancel()
            throw ConnectionError.sendFailed("cancelled")
        }
        connection?.cancel()
        connection = newConnection
        self.host = host
        self.port = port
        self.useTLS = useTLS
        Self.drain(newConnection)
    }

    /// TAK Server streams CoT back (other users' positions, pings). This
    /// client has no use for it, but leaving it unread lets the TCP receive
    /// window fill until the server stalls or drops the connection, so read
    /// and discard until the connection ends.
    private nonisolated static func drain(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, isComplete, error in
            guard !isComplete, error == nil else { return }
            drain(connection)
        }
    }

    private static func sendBytes(_ data: Data, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: ConnectionError.sendFailed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }
}

/// Same "resume exactly once" invariant as MQTTClient's `ResumeOnceBox`
/// (`stateUpdateHandler` can fire from any queue, in principle more than
/// once around a transition) — a separate, file-private copy rather than
/// sharing MQTTClient's `private` one across files.
private final class SendOnceBox<T: Sendable>: @unchecked Sendable {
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

private extension SendOnceBox where T == Void {
    func resume() {
        resume(returning: ())
    }
}
