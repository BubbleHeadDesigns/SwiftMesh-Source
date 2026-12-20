//
//  PendingContactsService.swift
//  SwiftMesh
//
//  Mirrors MeshCoreSession's cachedPendingContacts — contacts discovered via
//  advertisement but not yet persisted to the device's contact list (the
//  path a node takes when it is set to add selected node types only,
//  see DeviceTabView's Contact & Advertising Policy section). Without this,
//  enabling that toggle would silently strand newly-discovered nodes in the
//  package's session-only pending cache with no way to approve or dismiss
//  them. The cache itself isn't event-driven from outside the package, so
//  this re-reads it after every contact-related event.
//

import Foundation
import MeshCore

@MainActor
@Observable
final class PendingContactsService {
    private(set) var pending: [MeshContact] = []
    private(set) var lastError: String?

    /// Called with a contact now in the node's contact list — added by the
    /// node on its own (see `verify`) or approved here — so the contact
    /// mirror picks it up. The new-advert push no longer mirrors directly.
    var onAutoAdded: ((MeshContact) -> Void)?

    private weak var session: MeshCoreSession?
    private var eventsTask: Task<Void, Never>?
    /// Every contact the package has cached as pending, before checking.
    private var cachedPending: [MeshContact] = []
    /// Keys confirmed NOT in the node's contact list — genuinely pending.
    private var confirmedPending: Set<String> = []
    private var verifying: Set<String> = []

    func attach(session: MeshCoreSession) {
        self.session = session
        confirmedPending = []
        verifying = []
        eventsTask?.cancel()
        eventsTask = Task { [weak self] in
            guard let self else { return }
            self.refresh()
            let filter = EventFilter.eventType { event in
                switch event {
                case .newContact, .contact, .contactDeleted, .contactsEnd, .advertisement, .pathUpdate: true
                default: false
                }
            }
            let stream = await session.events(filter: filter)
            for await event in stream {
                switch event {
                // The firmware only sends these for nodes already in its
                // contact list, so a pending one that shows up here has
                // since been added (e.g. by another app, or approved on
                // the node) and isn't pending any more.
                case let .advertisement(publicKey), let .pathUpdate(publicKey):
                    self.dropIfPending(publicKeyHex: publicKey.hexString)
                default:
                    self.refresh()
                }
            }
        }
    }

    func detach() {
        eventsTask?.cancel()
        eventsTask = nil
    }

    private func refresh() {
        Task { [weak self] in
            guard let self, let session else { return }
            self.cachedPending = await session.cachedPendingContacts
            self.publish()
            for contact in self.cachedPending where !self.confirmedPending.contains(contact.id) {
                self.verify(contact)
            }
        }
    }

    private func dropIfPending(publicKeyHex: String) {
        guard cachedPending.contains(where: { $0.id == publicKeyHex }) else { return }
        Task { [weak self] in
            guard let self, let session = self.session else { return }
            _ = await session.popPendingContact(publicKey: publicKeyHex)
            self.cachedPending.removeAll { $0.id == publicKeyHex }
            self.confirmedPending.remove(publicKeyHex)
            self.publish()
        }
    }

    /// Shows only contacts confirmed missing from the node. Ones still being
    /// checked stay hidden so an auto-added node doesn't flash up.
    private func publish() {
        pending = cachedPending.filter { confirmedPending.contains($0.id) }
    }

    /// The firmware sends the same "new advert" push (which the package
    /// caches as pending) both when it heard a new node and did NOT add it
    /// — manual approval on, or the auto-add rules didn't match — and when
    /// it DID add it automatically. Treating every one as pending put
    /// auto-added nodes in Pending Approval even with manual approval off
    /// (reported from device). Ask the node whether it has the contact:
    /// if it does, it was auto-added, so drop it from pending and mirror it.
    private func verify(_ contact: MeshContact) {
        guard !verifying.contains(contact.id) else { return }
        verifying.insert(contact.id)
        Task { [weak self] in
            guard let self, let session = self.session else { return }
            defer { self.verifying.remove(contact.id) }
            do {
                try await session.waitUntilConnected()
                if let onNode = try await session.getContact(publicKey: contact.publicKey) {
                    _ = await session.popPendingContact(publicKey: contact.id)
                    self.cachedPending.removeAll { $0.id == contact.id }
                    self.onAutoAdded?(onNode)
                } else {
                    self.confirmedPending.insert(contact.id)
                }
            } catch {
                // Couldn't ask (timeout, disconnected): show it rather than
                // hide a contact that may really need approving.
                self.confirmedPending.insert(contact.id)
            }
            self.publish()
        }
    }

    /// Persists the contact to the device's contact list and removes it
    /// from the pending cache.
    func approve(_ contact: MeshContact) async {
        guard let session else { return }
        do {
            try await session.addContact(contact)
            _ = await session.popPendingContact(publicKey: contact.id)
            onAutoAdded?(contact)
            lastError = nil
            refresh()
        } catch {
            lastError = Self.describe(error)
        }
    }

    /// For add-contact, the firmware's "table full" (code 3) means the node's
    /// contact storage is full, not the transmit queue the generic summary
    /// describes.
    private static func describe(_ error: Error) -> String {
        if let meshError = error as? MeshCoreError {
            if meshError.deviceErrorCode == .tableFull {
                return "the node's contact list is full. Delete some contacts, or turn on \"Overwrite Oldest When Full\" in Device > Contact Discovery."
            }
            if let known = meshError.deviceErrorCode { return known.summary }
        }
        return error.userMessage
    }

    /// Drops the contact from the pending cache without adding it.
    func dismiss(_ contact: MeshContact) {
        Task { [weak self] in
            guard let self, let session else { return }
            _ = await session.popPendingContact(publicKey: contact.id)
            self.refresh()
        }
    }

    func dismissAll() {
        Task { [weak self] in
            guard let self, let session else { return }
            await session.flushPendingContacts()
            self.refresh()
        }
    }

    /// Persists every currently pending contact to the device's contact
    /// list. Snapshots `pending` before the loop starts rather than reading
    /// it fresh each iteration — an event arriving mid-loop (plausible,
    /// since addContact/popPendingContact can themselves trigger
    /// package-internal events) must not add a contact that only became
    /// pending after this was tapped.
    func approveAll() {
        let contactsToApprove = pending
        lastError = nil
        Task { [weak self] in
            guard let self, let session else { return }
            for contact in contactsToApprove {
                do {
                    try await session.addContact(contact)
                    _ = await session.popPendingContact(publicKey: contact.id)
                    self.onAutoAdded?(contact)
                } catch {
                    self.lastError = Self.describe(error)
                    // A full contact list rejects every remaining contact too.
                    if (error as? MeshCoreError)?.deviceErrorCode == .tableFull { break }
                }
            }
            self.refresh()
        }
    }
}
