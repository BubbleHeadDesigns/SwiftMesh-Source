//
//  SessionReadiness.swift
//  SwiftMesh
//
//  DeviceConnection.startSession() invokes `onNewSession` (which every
//  per-device service's `attach()` hangs off of) BEFORE calling
//  `session.start()` — deliberately, so a listener can register its event
//  subscriptions before the first event can possibly arrive. But that means
//  any *request/response* call a service makes as its first action (
//  getContacts, getChannels, getMessage, queryDevice, ...) races the
//  session's own handshake: `start()` is what actually connects the
//  transport, spins up the receive loop, and sends appStart. A request
//  fired before that finishes goes out over a transport that isn't
//  connected yet (or into a receive loop that doesn't exist yet), and –
//  confirmed live against a real node – silently fails (swallowed by the
//  call site's `try?`), leaving that service's local mirror never
//  populated on that connect (contacts stayed empty; channels/messages
//  quietly kept stale, previously-synced data instead of a fresh read).
//
//  Every service that does an initial fetch in `attach()` needs to wait
//  for the session to actually be connected first, while still subscribing
//  to live events immediately (dispatcher.subscribe() is safe to call
//  anytime — it just registers a continuation that starts receiving
//  once the receive loop exists).
//

import Foundation
import MeshCore

extension MeshCoreSession {
    /// Suspends until this session is connected and has the node's appStart
    /// reply, or throws if it reaches `.failed` first. Returns right away if
    /// the session has already finished its handshake.
    ///
    /// Bounded by `timeout` (default two minutes — comfortably longer than
    /// any single connect attempt plus the package's appStart timeout) so a
    /// session whose `start()` is never called, or that is torn down
    /// without ever publishing a terminal state, cannot park a service's
    /// attach task forever.
    func waitUntilConnected(timeout: Duration = .seconds(120)) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            // Fails as soon as the session does. Never returns on success:
            // `start()` publishes .connected as soon as the transport links
            // up, before the node has answered appStart, and a request fired
            // in that gap races the handshake (the exact problem this helper
            // exists to prevent; caught by SessionReadinessTests).
            group.addTask {
                for await state in await self.connectionState {
                    if case let .failed(error) = state { throw error }
                }
                throw MeshTransportError.notConnected
            }
            // Succeeds once the node's appStart reply has arrived.
            group.addTask {
                while await self.currentSelfInfo == nil {
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw MeshTransportError.connectionFailed("timed out waiting for the session to connect")
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }
}
