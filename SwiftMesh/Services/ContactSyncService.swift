//
//  ContactSyncService.swift
//  SwiftMesh
//
//  Mirrors the session's contact stream into `PersistedContact` rows, which
//  is what the UI actually queries (via SwiftData @Query) — the package's
//  own contact cache lives inside one `MeshCoreSession` and is lost on every
//  reconnect, so this is the durable copy. `attach` is called again each
//  time `DeviceConnection` builds a fresh session.
//

import Foundation
import MeshCore
import SwiftData

@MainActor
final class ContactSyncService {
    var onInitialSyncProgress: (MeshCoreSession, Int?, Int?) -> Void = { _, _, _ in }
    private var task: Task<Void, Never>?
    private var coalescedUpdateTask: Task<Void, Never>?

    /// A contact dump ("Refresh from Device", or the device pushing its
    /// table) arrives as one `.contact` event per row. Saving and running
    /// onMirrorUpdated (which rekeys prefix-keyed DM threads by scanning
    /// every direct message) per row made a 300-contact refresh cost
    /// 300 saves and 300 full scans on the main actor. Both now run once,
    /// shortly after the burst ends.
    private func scheduleCoalescedMirrorUpdate() {
        coalescedUpdateTask?.cancel()
        coalescedUpdateTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            do {
                try self.modelContext.save()
                self.onMirrorUpdated()
            } catch {
                bleLog("ContactSyncService: coalesced contact save failed")
            }
        }
    }
    private let modelContext: ModelContext
    /// Fired after every mirror pass that wrote contacts (initial/incremental
    /// fetch, manual refresh, or a live contact event). DeviceServices wires
    /// this to `MessagingCenter.rekeyPrefixKeyedDirectThreads()` so a direct
    /// thread created for a then-unknown sender is folded into the real
    /// contact's thread as soon as that contact is known.
    var onMirrorUpdated: @MainActor () -> Void = {}

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    func attach(session: MeshCoreSession, deviceProfileID: String) {
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            // Buffer changes across the snapshot and mirror, then apply them in wire order.
            let filter = EventFilter.eventType { event in
                switch event {
                case .contact, .contactDeleted: true
                default: false
                }
            }
            let stream = await session.reliableEvents(filter: filter)
            // Seed the session's own contact cache from the local mirror
            // BEFORE anything else happens on this session. The package
            // classifies an inbound packet as a Room Server post vs. a
            // direct message purely by looking the sender up in that
            // per-session cache (MeshCoreSession.handleReceivedData), and
            // the incremental `getContacts(since:)` below only ever puts the
            // changed delta into it — so, on every reconnect, a post from a
            // Room whose contact row hadn't changed arrived as a direct
            // message and was stored as a DM with four garbage prefix bytes
            // in its text. Nothing is sent to the device here; this is a
            // synchronous copy of what we already know.
            await session.seedContactCache(self.mirroredContacts(deviceProfileID: deviceProfileID))
            // attach() is called before session.start() (deliberately —
            // see SessionReadiness.swift), so the initial fetch has to wait
            // for the handshake to actually finish; firing it immediately
            // sends the request over a transport that isn't connected yet
            // and silently fails (swallowed by the `try?` below), which is
            // why contacts stayed empty on connect until this wait was
            // added — confirmed live against a real node.
            do {
                try await session.waitUntilConnected()
            } catch {
                // Previously this failure (and the getContacts() failure it
                // led to) was completely silent — no log, no UI signal —
                // which is exactly how "0 contacts synced" went unnoticed
                // until asked about directly. Log it now so a future
                // regression here is visible instead of just quietly
                // leaving the local mirror empty/stale again.
                bleLog("ContactSyncService: gave up waiting to connect: \(error)")
                return
            }
            guard !Task.isCancelled else { return }
            // A full fetch populates the local mirror immediately; live
            // updates arrive afterward via .contact/.newContact/.contactDeleted.
            var mirrored: [Data: MeshContact] = [:]
            self.onInitialSyncProgress(session, 0, nil)
            await self.fetchAndMirror(session: session, deviceProfileID: deviceProfileID, didMirror: { contacts in
                for contact in contacts { mirrored[contact.publicKey] = contact }
            }) { loaded, total in
                self.onInitialSyncProgress(session, loaded, total)
            }
            self.onInitialSyncProgress(session, nil, nil)
            guard !Task.isCancelled else { return }

            for await event in stream {
                guard !Task.isCancelled else { return }
                guard Self.needsReplay(event, mirrored: &mirrored) else { continue }
                self.handle(event, deviceProfileID: deviceProfileID)
            }
        }
    }

    /// Consume each snapshot echo once. A delete or edit invalidates the
    /// comparison so a subsequent re-add is applied in wire order.
    static func needsReplay(_ event: MeshEvent, mirrored: inout [Data: MeshContact]) -> Bool {
        switch event {
        case let .contact(contact):
            return mirrored.removeValue(forKey: contact.publicKey) != contact
        case let .contactDeleted(key):
            mirrored.removeValue(forKey: key)
            return true
        default:
            return true
        }
    }

    func detach() {
        task?.cancel()
        task = nil
    }

    /// User-triggered re-fetch (ContactsListView's "Refresh from Device").
    /// Previously that button called `session.getContacts()` directly and
    /// discarded the result — getContacts() only *returns* the list, it
    /// doesn't emit `.contact`/`.newContact` events for what it fetched
    /// (confirmed by reading the package's own `fetchContacts`), so the
    /// button fetched real data over BLE and then threw it away, updating
    /// nothing. Routing it through here actually mirrors the result.
    @discardableResult
    func refresh(session: MeshCoreSession, deviceProfileID: String) async -> Bool {
        // A manual refresh always does a full fetch, so it also removes
        // contacts the radio no longer has.
        await fetchAndMirror(session: session, deviceProfileID: deviceProfileID, forceFull: true)
    }

    /// How often a connect does a full contact fetch instead of the
    /// incremental one. Only a full fetch can reveal contacts deleted on
    /// the radio, or evicted by "overwrite oldest", while disconnected.
    static let fullSyncInterval: TimeInterval = 24 * 60 * 60

    private static func lastFullSyncKey(_ profileID: String) -> String {
        "contactSync.lastFullSync.\(profileID)"
    }

    /// How many of the radio's contacts the last full fetch deliberately
    /// didn't mirror (hashtag "contacts" belong to channels), so the
    /// incremental count check doesn't take them as missing.
    private static func unmirroredCountKey(_ profileID: String) -> String {
        "contactSync.unmirroredCount.\(profileID)"
    }

    private static func isUnmirrored(_ contact: MeshContact) -> Bool {
        contact.advertisedName.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#")
    }

    /// Call after adding or importing a contact on the device. The device
    /// answers those commands with a bare OK and emits no `.contact` event, so
    /// without this the new contact only appeared in the list after the next
    /// reconnect or a manual Refresh from Device.
    ///
    /// The incremental fetch normally picks it up, since the device stamps it
    /// with its own current time. If the node's clock is behind the phone's,
    /// that stamp can be older than the newest mirrored contact and the
    /// incremental fetch skips it; in that case fall back to a full fetch.
    func refreshAfterAdding(session: MeshCoreSession, deviceProfileID: String, publicKey: Data?) async {
        var ok = await fetchAndMirror(session: session, deviceProfileID: deviceProfileID)
        if ok, let publicKey, !isMirrored(publicKeyHex: publicKey.hexString, deviceProfileID: deviceProfileID) {
            ok = await fetchAndMirror(session: session, deviceProfileID: deviceProfileID, forceFull: true)
        }
        if !ok {
            bleLog("ContactSyncService: refresh after adding a contact failed; it will appear after the next sync")
        }
    }

    private func isMirrored(publicKeyHex: String, deviceProfileID: String) -> Bool {
        let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate {
            $0.deviceProfileID == deviceProfileID && $0.publicKeyHex == publicKeyHex
        })
        return ((try? modelContext.fetchCount(descriptor)) ?? 0) > 0
    }

    @discardableResult
    private func fetchAndMirror(session: MeshCoreSession, deviceProfileID: String, forceFull: Bool = false, didMirror: (([MeshContact]) -> Void)? = nil, progress: ((Int, Int) -> Void)? = nil) async -> Bool {
        do {
            let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.deviceProfileID == deviceProfileID })
            var existingContacts = try modelContext.fetch(descriptor)
            // A first-time device has no local mirror and therefore asks for
            // its complete contact table. Subsequent reconnects request only
            // contacts the companion changed since the newest local record.
            // Leave a one-second overlap because firmware timestamps are
            // second-granularity and the protocol's cutoff is exclusive.
            let now = Date()
            let latestLocalModification = existingContacts
                .map(\.lastModified)
                .filter { $0 <= now }
                .max()
            let lastFullSync = UserDefaults.standard.object(forKey: Self.lastFullSyncKey(deviceProfileID)) as? Date
            let isFullSync = forceFull
                || latestLocalModification == nil
                || lastFullSync.map { now.timeIntervalSince($0) > Self.fullSyncInterval } ?? true
            let result = try await session.getContactsReportingTotal(
                since: isFullSync ? nil : latestLocalModification?.addingTimeInterval(-1)
            )
            try Task.checkCancellation()
            // The live event stream mirrors these same frames during the await.
            // Include pending inserts before pruning and indexing the batch.
            existingContacts = try modelContext.fetch(descriptor)
            let contacts = result.contacts
            // The contacts-start frame reports the radio's whole table size
            // (not just this fetch's), so this line shows on every sync how
            // the radio's count compares to what the app holds.
            bleLog("ContactSyncService: \(isFullSync ? "full" : "incremental") fetch — radio reports \(result.reportedTotal.map(String.init) ?? "unknown") contacts, received \(contacts.count), app has \(existingContacts.count)")
            if isFullSync {
                UserDefaults.standard.set(contacts.filter(Self.isUnmirrored).count, forKey: Self.unmirroredCountKey(deviceProfileID))
                // Prune only when the stream was complete: the device's
                // reported total must match what arrived, or a cut-short
                // fetch would delete real contacts.
                if let total = result.reportedTotal, total == contacts.count {
                    pruneContactsMissingFromDevice(
                        returnedKeys: Set(contacts.map { $0.publicKey.hexString.lowercased() }),
                        existingContacts: &existingContacts
                    )
                    UserDefaults.standard.set(now, forKey: Self.lastFullSyncKey(deviceProfileID))
                } else {
                    bleLog("ContactSyncService: full fetch incomplete (\(contacts.count) of \(result.reportedTotal.map(String.init) ?? "unknown")); not pruning")
                }
            }
            guard !contacts.isEmpty else {
                if isFullSync {
                    try modelContext.save()
                    onMirrorUpdated()
                } else if Self.needsFullFetch(reportedTotal: result.reportedTotal, localCount: existingContacts.count + unmirroredCount(deviceProfileID)) {
                    bleLog("ContactSyncService: app has fewer contacts than the radio reports; running a full fetch")
                    return await fetchAndMirror(session: session, deviceProfileID: deviceProfileID, forceFull: true, didMirror: didMirror, progress: progress)
                }
                return true
            }
            // `Dictionary(uniqueKeysWithValues:)` traps if the local store
            // ever has two PersistedContact rows for the same
            // publicKeyHex under different `id`s (e.g. a restored backup's
            // `id` scheme not matching a later normal sync's) — confirmed
            // live via a TestFlight crash report. Build it by hand instead
            // so a pre-existing duplicate self-heals (keep whichever was
            // modified more recently, delete the stale row) rather than
            // crashing the whole app on every contact sync from then on.
            var contactsByPublicKey: [String: PersistedContact] = [:]
            for contact in existingContacts {
                if let duplicate = contactsByPublicKey[contact.publicKeyHex.lowercased()] {
                    let (keep, discard) = contact.lastModified >= duplicate.lastModified ? (contact, duplicate) : (duplicate, contact)
                    contactsByPublicKey[contact.publicKeyHex.lowercased()] = keep
                    modelContext.delete(discard)
                } else {
                    contactsByPublicKey[contact.publicKeyHex.lowercased()] = contact
                }
            }
            for (index, contact) in contacts.enumerated() {
                try upsert(contact, deviceProfileID: deviceProfileID, existingContacts: &contactsByPublicKey)
                // A companion can return several hundred contacts at once.
                // Keep the single-fetch batch optimization, but hand the
                // main actor back to SwiftUI regularly so opening a channel
                // or bringing up the keyboard never waits for the entire
                // synchronization pass to finish.
                if index > 0, index.isMultiple(of: 25) {
                    progress?(index + 1, contacts.count)
                    await Task.yield()
                }
            }
            try modelContext.save()
            didMirror?(contacts)
            onMirrorUpdated()
            if !isFullSync, Self.needsFullFetch(reportedTotal: result.reportedTotal, localCount: localContactCount(deviceProfileID) + unmirroredCount(deviceProfileID)) {
                bleLog("ContactSyncService: app has fewer contacts than the radio reports; running a full fetch")
                return await fetchAndMirror(session: session, deviceProfileID: deviceProfileID, forceFull: true, didMirror: didMirror, progress: progress)
            }
            return true
        } catch {
            bleLog("ContactSyncService: getContacts() failed: \(error)")
            return false
        }
    }

    /// An incremental fetch only returns contacts modified after the newest
    /// local one, so a contact the radio stamped earlier (its clock behind
    /// the phone's, or added while another app was connected) is skipped
    /// until the daily full fetch. The contacts-start frame reports the
    /// radio's whole table, so holding fewer than that means some were
    /// missed. Only "fewer": the mirror deliberately keeps blocked and
    /// annotated rows the radio no longer has, so "more" is normal.
    nonisolated static func needsFullFetch(reportedTotal: Int?, localCount: Int) -> Bool {
        guard let reportedTotal else { return false }
        return localCount < reportedTotal
    }

    private func unmirroredCount(_ deviceProfileID: String) -> Int {
        UserDefaults.standard.integer(forKey: Self.unmirroredCountKey(deviceProfileID))
    }

    private func localContactCount(_ deviceProfileID: String) -> Int {
        let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.deviceProfileID == deviceProfileID })
        return (try? modelContext.fetchCount(descriptor)) ?? 0
    }

    /// Deletes mirror rows for contacts a complete full fetch didn't return
    /// (deleted on the radio, or evicted by "overwrite oldest"). Rows that
    /// carry local-only data the user would lose, a block or private notes,
    /// are kept. Messages are stored separately and are not touched.
    private func pruneContactsMissingFromDevice(returnedKeys: Set<String>, existingContacts: inout [PersistedContact]) {
        var kept: [PersistedContact] = []
        var removed = 0
        for row in existingContacts {
            let onDevice = returnedKeys.contains(row.publicKeyHex.lowercased())
            if onDevice || row.isBlocked || !row.notes.isEmpty {
                kept.append(row)
            } else {
                modelContext.delete(row)
                removed += 1
            }
        }
        if removed > 0 {
            bleLog("ContactSyncService: removed \(removed) contacts no longer on the device")
        }
        existingContacts = kept
    }

    /// Rebuilds `MeshContact` values from the local SwiftData mirror so the
    /// package's per-session cache can be seeded (see `attach`). Hashtag
    /// "contacts" are never mirrored (see `upsert`), so nothing is filtered
    /// here; a row whose stored key doesn't decode is skipped.
    private func mirroredContacts(deviceProfileID: String) -> [MeshContact] {
        let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.deviceProfileID == deviceProfileID })
        let rows = (try? modelContext.fetch(descriptor)) ?? []
        return rows.compactMap(\.meshContact)
    }

    /// Mirrors one contact known to be in the node's contact list.
    func mirror(_ contact: MeshContact, deviceProfileID: String) {
        upsert(contact, deviceProfileID: deviceProfileID)
        do {
            try modelContext.save()
            onMirrorUpdated()
        } catch {
            bleLog("ContactSyncService: contact mirror save failed")
        }
    }

    private func handle(_ event: MeshEvent, deviceProfileID: String) {
        switch event {
        // Not `.newContact` (PUSH_CODE_NEW_ADVERT): the firmware sends it
        // both for a node it heard but did NOT add (manual approval, or the
        // auto-add rules didn't match) and for one it added automatically.
        // Mirroring every one made unapproved nodes look like messageable
        // contacts the device didn't have. PendingContactsService asks the
        // device about each one and hands real contacts to `mirror(_:)`.
        case let .contact(contact):
            upsert(contact, deviceProfileID: deviceProfileID)
            scheduleCoalescedMirrorUpdate()
        case let .contactDeleted(publicKey):
            delete(publicKeyHex: publicKey.hexString, deviceProfileID: deviceProfileID)
            try? modelContext.save()
        default:
            break
        }
    }

    private func upsert(_ contact: MeshContact, deviceProfileID: String) {
        let keyHex = contact.publicKey.hexString
        // MeshCore group chats can be surfaced by the companion contact feed
        // with hashtag names. They belong to the channel table and must not
        // be retained as individual addressable nodes.
        if Self.isUnmirrored(contact) {
            delete(publicKeyHex: keyHex, deviceProfileID: deviceProfileID)
            return
        }
        let recordID = "\(deviceProfileID):\(keyHex)"
        let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.id == recordID })
        if let existing = try? modelContext.fetch(descriptor).first {
            existing.typeRawValue = contact.typeRawValue
            existing.flagsRawValue = contact.flags.rawValue
            existing.advertisedName = contact.advertisedName
            existing.lastAdvertisement = contact.lastAdvertisement
            existing.lastModified = contact.lastModified
            existing.latitude = contact.latitude
            existing.longitude = contact.longitude
            existing.outPathLength = contact.outPathLength
            existing.outPathHex = contact.outPath.hexString
        } else {
            let record = PersistedContact(
                id: recordID,
                deviceProfileID: deviceProfileID,
                publicKeyHex: keyHex,
                typeRawValue: contact.typeRawValue,
                flagsRawValue: contact.flags.rawValue,
                advertisedName: contact.advertisedName,
                lastAdvertisement: contact.lastAdvertisement,
                lastModified: contact.lastModified,
                latitude: contact.latitude,
                longitude: contact.longitude,
                outPathLength: contact.outPathLength,
                outPathHex: contact.outPath.hexString
            )
            modelContext.insert(record)
        }
    }

    /// After a batch yield, a live event may have inserted a previously
    /// unknown contact. Check only index misses, including unsaved rows.
    func upsert(
        _ contact: MeshContact,
        deviceProfileID: String,
        existingContacts: inout [String: PersistedContact]
    ) throws {
        let keyHex = contact.publicKey.hexString.lowercased()
        if existingContacts[keyHex] == nil {
            let recordID = "\(deviceProfileID):\(keyHex)"
            let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.id == recordID })
            existingContacts[keyHex] = try modelContext.fetch(descriptor).first
        }
        if Self.isUnmirrored(contact) {
            if let existing = existingContacts.removeValue(forKey: keyHex) {
                modelContext.delete(existing)
            }
            return
        }

        if let existing = existingContacts[keyHex] {
            existing.typeRawValue = contact.typeRawValue
            existing.flagsRawValue = contact.flags.rawValue
            existing.advertisedName = contact.advertisedName
            existing.lastAdvertisement = contact.lastAdvertisement
            existing.lastModified = contact.lastModified
            existing.latitude = contact.latitude
            existing.longitude = contact.longitude
            existing.outPathLength = contact.outPathLength
            existing.outPathHex = contact.outPath.hexString
            return
        }

        let record = PersistedContact(
            id: "\(deviceProfileID):\(keyHex)",
            deviceProfileID: deviceProfileID,
            publicKeyHex: keyHex,
            typeRawValue: contact.typeRawValue,
            flagsRawValue: contact.flags.rawValue,
            advertisedName: contact.advertisedName,
            lastAdvertisement: contact.lastAdvertisement,
            lastModified: contact.lastModified,
            latitude: contact.latitude,
            longitude: contact.longitude,
            outPathLength: contact.outPathLength,
            outPathHex: contact.outPath.hexString
        )
        modelContext.insert(record)
        existingContacts[keyHex] = record
    }

    private func delete(publicKeyHex: String, deviceProfileID: String) {
        let recordID = "\(deviceProfileID):\(publicKeyHex)"
        let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate { $0.id == recordID })
        if let existing = try? modelContext.fetch(descriptor).first {
            modelContext.delete(existing)
        }
    }
}
