//
//  ContactDetailView.swift
//  SwiftMesh
//

import SwiftUI
import SwiftData
import MeshCore

struct ContactDetailView: View {
    let connection: DeviceConnection
    let services: DeviceServices
    @Bindable var contact: PersistedContact
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.isInDetailColumn) private var isInDetailColumn
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var showingPaths = false
    @State private var manualPathText = ""
    @State private var showingRemoteCLI = false
    @State private var confirmingRemoteCLI = false
    @State private var showingRepeaterAdmin = false
    @State private var exportedURI: String?
    @State private var actionError: String?
    @State private var showingRemoveWarning = false
    @State private var shareStatus: String?
    private let actionToast = ActionToastCenter.shared

    var body: some View {
        // Presented as a sheet from ContactsListView wherever
        // PlatformIdiom.wantsSidebarStyle is true (macOS, and sidebar-style
        // iPad) — see PlatformIdiom.swift and ContactsListView's platform
        // split. Pushing via NavigationStack reliably failed to activate
        // there (confirmed live, repeatedly: the row's tap correctly
        // updated the selection state every time, but the destination
        // never appeared). NavigationStack wraps this so it still gets its
        // own title bar and toolbar as a sheet.
        if isInDetailColumn {
            // A column of the three-column layout (WorkspaceDetailPanes),
            // which supplies the navigation stack.
            content
        } else if PlatformIdiom.wantsSidebarStyle(horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass) {
            NavigationStack {
                content
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    }
            }
            #if os(macOS)
            // See DeviceScannerView: a Form-rooted sheet with no explicit
            // size can render with ~zero height on macOS instead of sizing
            // itself sensibly. iOS/iPadOS sheets size themselves fine
            // without this.
            .frame(minWidth: 420, minHeight: 480)
            #endif
        } else {
            // iPhone: pushed via NavigationStack from ContactsListView,
            // which gets the normal back-swipe/back-button chrome for free.
            content
        }
    }

    private var content: some View {
        Form {
            Section {
                LabeledContent("Name", value: contact.advertisedName)
                LabeledContent("Type", value: typeLabel)
                LabeledContent("Public Key", value: String(contact.publicKeyHex.prefix(16)) + "…")
                LabeledContent("Last Seen", value: contact.lastAdvertisement.formatted())
                if contact.hasLocation {
                    LabeledContent("Location", value: String(format: "%.5f, %.5f", contact.latitude, contact.longitude))
                }
                LabeledContent("Path", value: contact.isFloodPath ? "Flood (unknown)" : "\(decodePathLen(contact.outPathLength)?.hopCount ?? 0) hop(s)")
                if let actionError {
                    LabeledContent("Action failed") {
                        Text(actionError).foregroundStyle(Color.accessibleError).font(.caption)
                    }
                }
            }

            Section {
                Toggle("Favorite", isOn: Binding(
                    get: { contact.isFavorite },
                    set: { newValue in
                        Task { await setFlag(.favorite, to: newValue, label: "Favorite") }
                    }
                ))
                Toggle("Auto-Add", isOn: $contact.autoAddEnabled)
                Toggle("Blocked", isOn: $contact.isBlocked)
                TextField("Notes", text: $contact.notes, axis: .vertical)
            }

            ContactAppearanceSection(contact: contact)

            // Remote CLI is companion protocol version 14 (MeshCore v1.18);
            // older firmware ignores the permission bit and the CLI command.
            if contact.typeRawValue == ContactType.chat.rawValue,
               (connection.deviceInfo?.firmwareVersion ?? 0) >= 14 {
                Section {
                    Toggle("Allow Remote CLI", isOn: Binding(
                        get: { ContactFlags(rawValue: contact.flagsRawValue).contains(.remoteCLI) },
                        set: { newValue in
                            if newValue {
                                confirmingRemoteCLI = true
                            } else {
                                setRemoteCLI(false)
                            }
                        }
                    ))
                    Button("Command Line", systemImage: "terminal") { showingRemoteCLI = true }
                } header: {
                    Text("Remote CLI")
                } footer: {
                    Text("Allow Remote CLI lets this contact run CLI commands on your node over the mesh, including changing radio settings, renaming it and rebooting it. Off by default. Command Line sends commands to this contact; it only answers if it has allowed Remote CLI for your node. Shown because your node runs MeshCore v1.18 or later; the other node needs it too.")
                }
            }

            Section("Routing") {
                Button("Paths", systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
                    showingPaths = true
                }
            }

            Section("Manual Path") {
                TextField("Hex path bytes (e.g. a1b2c3)", text: $manualPathText)
                Button("Set Path") {
                    Task { await setManualPath() }
                }
                .disabled(manualPathText.isEmpty)
                Button("Reset to Flood Routing") {
                    Task { await resetPath() }
                }
            }

            Section("Share") {
                Button("Export as URI / QR") {
                    Task { await exportURI() }
                }
                if let exportedURI {
                    if let image = QRCodeGenerator.image(for: exportedURI) {
                        image.interpolation(.none).resizable().scaledToFit().frame(maxWidth: 220)
                            .accessibilityLabel("QR code for \(contact.advertisedName)'s contact card")
                    }
                    ShareLink(item: exportedURI)
                }
                Button("Broadcast to Nearby Nodes") {
                    Task { await shareToMesh() }
                }
                if let shareStatus {
                    Text(shareStatus).font(.caption).foregroundStyle(shareStatus == "Shared." ? .green : .red)
                }
            }

            if let hopSNRs = contact.lastTraceHopSNRs, !hopSNRs.isEmpty {
                Section("Last Path Trace") {
                    PathSparklineView(hopSNRs: hopSNRs)
                    if let lastTraceAt = contact.lastTraceAt {
                        Text(lastTraceAt, style: .relative).font(.caption2).foregroundStyle(.secondary)
                            + Text(" ago")
                    }
                }
            }

            if contact.typeRawValue == ContactType.repeater.rawValue || contact.typeRawValue == ContactType.room.rawValue {
                Section("Administration") {
                    Button("Open Admin Console") { showingRepeaterAdmin = true }
                }
            }

            Section {
                Button("Remove Contact", role: .destructive) { showingRemoveWarning = true }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(contact.advertisedName)
        .sheet(isPresented: $showingPaths) {
            ContactPathsView(connection: connection, services: services, contact: contact)
        }
        .sheet(isPresented: $showingRemoteCLI) {
            RepeaterCLIConsoleView(services: services, contact: contact, mode: .companion)
        }
        .alert("Allow Remote CLI?", isPresented: $confirmingRemoteCLI) {
            Button("Cancel", role: .cancel) {}
            Button("Allow", role: .destructive) { setRemoteCLI(true) }
        } message: {
            Text("\(contact.advertisedName) will be able to change your node's radio settings, rename it and reboot it over the mesh. Only allow people you trust.")
        }
        .sheet(isPresented: $showingRepeaterAdmin) {
            RepeaterAdminView(connection: connection, services: services, contact: contact)
        }
        .alert("Remove This Contact?", isPresented: $showingRemoveWarning) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { Task { await removeContact() } }
        } message: {
            Text("Removes \(contact.advertisedName) from the device's contact list. It will reappear if it advertises again and auto-add is on.")
        }
    }

    private var typeLabel: String {
        switch contact.typeRawValue {
        case ContactType.repeater.rawValue: "Repeater"
        case ContactType.room.rawValue: "Room Server"
        default: "Chat"
        }
    }

    private func setRemoteCLI(_ allowed: Bool) {
        Task { await setFlag(.remoteCLI, to: allowed, label: allowed ? "Allow Remote CLI" : "Revoke Remote CLI") }
    }

    /// Changes one flag on the device, then mirrors the device's result
    /// locally. The toggle used to flip locally first, so a failed sync
    /// showed Remote CLI as revoked while the node still granted it; and it
    /// pushed the whole local flags byte, so any stale or imported bit in
    /// the local copy rode along with an unrelated Favorite change. Starting
    /// from the device's own flags and changing only this bit avoids both.
    private func setFlag(_ flag: ContactFlags, to enabled: Bool, label: String) async {
        guard let session = connection.currentSession, let key = Data(hexString: contact.publicKeyHex) else {
            reportFlagFailure(label, reason: "the device isn't connected")
            return
        }
        do {
            guard let meshContact = try await session.getContact(publicKey: key) else {
                reportFlagFailure(label, reason: "the device no longer knows this contact")
                return
            }
            var flags = meshContact.flags
            if enabled { flags.insert(flag) } else { flags.remove(flag) }
            try await session.changeContactFlags(meshContact, flags: flags)
            // Read back what the node stored rather than trusting the write.
            let stored = (try? await session.getContact(publicKey: key))?.flags ?? flags
            contact.flagsRawValue = stored.rawValue
            try? modelContext.save()
            if stored.contains(flag) != enabled {
                reportFlagFailure(label, reason: "the node kept the old setting")
            } else {
                actionError = nil
            }
        } catch {
            reportFlagFailure(label, reason: error.userMessage)
        }
    }

    private func reportFlagFailure(_ label: String, reason: String) {
        actionError = "\(label) failed: \(reason). Nothing was changed on the device."
        ActionToastCenter.shared.show("\(label) failed. Nothing was changed on the device.")
    }

    private func setManualPath() async {
        guard let session = connection.currentSession, let key = Data(hexString: contact.publicKeyHex) else {
            actionError = "Not connected."
            return
        }
        guard let pathData = Data(hexString: manualPathText) else {
            actionError = "\"\(manualPathText)\" isn't valid hex."
            return
        }
        do {
            guard let meshContact = try await session.getContact(publicKey: key) else {
                actionError = "Device no longer knows this contact."
                return
            }
            try await session.changeContactPath(meshContact, path: pathData)
            await refreshFromNode(session: session, key: key)
            manualPathText = ""
            actionError = nil
            actionToast.show("Manual path set")
        } catch {
            actionError = "Couldn't set the path: \(error.userMessage)"
        }
    }

    private func resetPath() async {
        guard let session = connection.currentSession, let key = Data(hexString: contact.publicKeyHex) else {
            actionError = "Not connected."
            return
        }
        do {
            try await session.resetPath(publicKey: key)
            await refreshFromNode(session: session, key: key)
            actionError = nil
            actionToast.show("Reset to flood routing")
        } catch {
            actionError = "Couldn't reset the path: \(error.userMessage)"
        }
    }

    /// Re-reads this contact from the node into the local mirror. Path
    /// changes are answered with a bare OK and no contact event, so the
    /// Path row kept showing the old route (e.g. "0 hop(s)" after Reset to
    /// Flood Routing) until the next full sync — reported from device.
    private func refreshFromNode(session: MeshCoreSession, key: Data) async {
        guard let updated = try? await session.getContact(publicKey: key) else { return }
        services.contacts.mirror(updated, deviceProfileID: connection.profileID)
    }

    private func shareToMesh() async {
        guard let session = connection.currentSession, let key = Data(hexString: contact.publicKeyHex) else {
            shareStatus = "Not connected."
            return
        }
        shareStatus = "Broadcasting…"
        actionToast.show("Broadcasting…")
        // tableFull is transient by definition ("retry later"): the radio's
        // TX queue drains as airtime frees up, so a share attempted right
        // after other traffic can fail once and succeed a moment later.
        // Confirmed live: this surfaced to a user as the raw
        // "deviceError(code: 3)". The original 3 attempts over ~3s wasn't
        // nearly enough budget — confirmed live again, this time failing
        // EVERY attempt, not just occasionally: whatever this queue is
        // waiting on (plausibly the node's own periodic advertisement
        // cycle, which runs on the order of tens of seconds, not single
        // digits) doesn't clear inside a 3-second window. Budgeted to 60s,
        // matching the retry pattern ChannelsManageView.withConnectionRetry
        // already uses for the same class of "device busy, keep trying"
        // problem.
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            do {
                try await session.shareContact(publicKey: key)
                shareStatus = "Shared with nearby nodes."
                actionToast.show("Contact broadcast to nearby nodes")
                return
            } catch {
                guard let meshError = error as? MeshCoreError,
                      meshError.deviceErrorCode == .tableFull else {
                    shareStatus = "Couldn't share: \(friendlyDescription(of: error))"
                    actionToast.show("Broadcast failed — \(friendlyDescription(of: error))")
                    return
                }
                shareStatus = "Node busy — retrying…"
                try? await Task.sleep(for: .seconds(2))
            }
        }
        shareStatus = "Couldn't share: the node's transmit queue stayed full for 60s."
        actionToast.show("Broadcast failed — node's transmit queue stayed full")
    }

    private func friendlyDescription(of error: Error) -> String {
        if let meshError = error as? MeshCoreError, let known = meshError.deviceErrorCode {
            return known.summary
        }
        return error.userMessage
    }

    private func removeContact() async {
        if let error = await ContactActions.remove(contact, session: connection.currentSession, modelContext: modelContext) {
            actionError = error
        } else {
            dismiss()
        }
    }

    /// Asks the companion for the contact's card. The firmware's import
    /// command expects the contact's signed advert, which only the radio
    /// holds; a card rebuilt from the local mirror (the old approach) used
    /// the contact-table layout instead and was likely rejected on import.
    private func exportURI() async {
        guard let publicKey = Data(hexString: contact.publicKeyHex), publicKey.count == 32 else {
            actionError = "Couldn't export: this contact does not have a valid public key."
            return
        }
        guard let session = connection.currentSession else {
            actionError = "Connect to the companion to export this contact's card."
            return
        }
        do {
            exportedURI = try await session.exportContact(publicKey: publicKey)
            actionError = nil
        } catch {
            actionError = "Couldn't export the contact card: \(error.localizedDescription)"
        }
    }
}
