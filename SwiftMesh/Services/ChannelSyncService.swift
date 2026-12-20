//
//  ChannelSyncService.swift
//  SwiftMesh
//
//  Mirrors the device's channel table into `PersistedChannel` rows on every
//  connect, so a full sync ("download all contacts, channels, and available
//  messages") doesn't depend on the user happening to open the Channels
//  sheet first. Previously `ChannelsManageView.syncChannelsFromDevice()` was
//  the *only* place this read ever ran, so a node's existing channels (e.g.
//  a pre-configured "Public" at index 0) stayed invisible to the app until
//  that sheet was opened by hand.
//
//  There's no live "channel changed" event in the package (unlike contacts,
//  which have .contact/.newContact/.contactDeleted) — channel config only
//  changes in response to this app's own writes, which already mirror
//  locally at the write site (see ChannelsManageView.writeChannel). So this
//  service only needs a one-shot fetch per `attach`, not a long-lived event
//  subscription.
//

import Foundation
import MeshCore
import SwiftData
import os

@MainActor
final class ChannelSyncService {
    private var task: Task<Void, Never>?
    private let modelContext: ModelContext
    private let logger = Logger(subsystem: "dev.swiftmesh.mesh", category: "Channels")

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    func attach(session: MeshCoreSession, deviceProfileID: String) {
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            await self.sync(session: session, deviceProfileID: deviceProfileID)
        }
    }

    /// Re-reads the device's channel table now (pull to refresh).
    func refresh(session: MeshCoreSession, deviceProfileID: String) async {
        await sync(session: session, deviceProfileID: deviceProfileID)
    }

    func detach() {
        task?.cancel()
        task = nil
    }

    /// Reads the device's full channel table and mirrors any slot this app
    /// doesn't already know about (or knows with stale contents) into
    /// `PersistedChannel`. The device is the source of truth: a slot
    /// reconfigured elsewhere (another app, or the node itself) corrects the
    /// local mirror rather than leaving a stale name/secret in place.
    private func sync(session: MeshCoreSession, deviceProfileID: String) async {
        // attach() runs before session.start() (deliberately — see
        // SessionReadiness.swift), so queryDevice()/getChannels() must wait
        // for the handshake to finish or they fire over an unconnected
        // transport and fail silently. Confirmed live: without this wait,
        // maxChannels came back 0 (falling through to the stale 8-slot
        // default) and getChannels() never actually reached the device, so
        // the local mirror was left holding whatever an earlier session had
        // synced instead of a fresh read.
        do {
            try await session.waitUntilConnected()
        } catch {
            bleLog("ChannelSyncService: gave up waiting to connect: \(error)")
            return
        }
        guard !Task.isCancelled else { return }
        // maxChannels comes from the device's own capabilities query rather
        // than DeviceConnection.deviceInfo, since this attach() runs before
        // DeviceConnection has necessarily finished its own queryDevice().
        var maxChannels = 0
        do {
            maxChannels = try await session.queryDevice().maxChannels
        } catch {
            bleLog("ChannelSyncService: queryDevice() failed, falling back to 8 slots: \(error)")
        }
        let count = maxChannels > 0 ? min(maxChannels, Int(UInt8.max)) : 8
        let slotRange = UInt8(0)..<UInt8(count)

        // getChannels() doesn't retry per-index internally — on a BLE link
        // that hasn't fully stabilized right after connect (the common case:
        // this runs from attach(), moments after the handshake), some
        // indices land in `missing` instead of `received` and were
        // previously just dropped: that slot never got persisted, ever,
        // until the next full reconnect happened to catch it, which is
        // exactly how a channel kept showing as "Channel N" indefinitely
        // even though the device genuinely has a name for it. Retry only
        // what's missing a few times before giving up.
        var received: [ChannelInfo] = []
        var pending = Array(slotRange)
        for attempt in 0..<4 {
            guard !pending.isEmpty, !Task.isCancelled else { break }
            let result: (received: [ChannelInfo], missing: [UInt8])
            do {
                result = try await session.getChannels(indices: pending)
            } catch {
                bleLog("ChannelSyncService: getChannels() failed (attempt \(attempt)): \(error)")
                break
            }
            received += result.received
            pending = result.missing
            if !pending.isEmpty, attempt < 3 {
                try? await Task.sleep(for: .seconds(1))
            }
        }
        if !pending.isEmpty {
            logger.error("gave up syncing channel indices \(pending, privacy: .public) for profile \(deviceProfileID, privacy: .public) after retries — will retry on next connect")
        }

        let descriptor = FetchDescriptor<PersistedChannel>(
            predicate: #Predicate { $0.deviceProfileID == deviceProfileID }
        )
        let existingByID = Dictionary(
            uniqueKeysWithValues: ((try? modelContext.fetch(descriptor)) ?? []).map { ($0.id, $0) }
        )

        var didChange = false
        for info in received where !Self.isEmptySlot(info) {
            let id = "\(deviceProfileID):\(info.index)"
            if let existing = existingByID[id] {
                if existing.name != info.name || existing.secretHex != info.secret.hexString {
                    existing.name = info.name
                    existing.secretHex = info.secret.hexString
                    didChange = true
                }
                continue
            }
            modelContext.insert(PersistedChannel(
                deviceProfileID: deviceProfileID,
                index: info.index,
                name: info.name,
                secretHex: info.secret.hexString
            ))
            didChange = true
        }
        if didChange { try? modelContext.save() }

        // The device is the source of truth in both directions: a slot it
        // reports as empty (cleared by another app or on the node) no
        // longer has a channel, so the local mirror drops it too, rather
        // than keeping a stale name in notifications and a stale secret in
        // echo decryption. Only slots the device actually answered for;
        // slots that timed out (`pending`) are left alone.
        for info in received where Self.isEmptySlot(info) {
            if let stale = existingByID["\(deviceProfileID):\(info.index)"] {
                ChannelLocalCleanup.forget(stale, in: modelContext)
            }
        }
    }

    /// Mirrors `ChannelsManageView.isEmptySlot`: a slot only counts as
    /// occupied if it has a name OR key material — matching what
    /// joinOrCreate() there treats as "free" avoids the two views disagreeing
    /// about which slots are in use.
    private static func isEmptySlot(_ info: ChannelInfo) -> Bool {
        info.name.isEmpty && info.secret.allSatisfy { $0 == 0 }
    }
}
