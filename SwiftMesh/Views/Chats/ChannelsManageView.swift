//
//  ChannelsManageView.swift
//  SwiftMesh
//

import SwiftUI
import SwiftData
import MeshCore

struct ChannelsManageView: View {
    let connection: DeviceConnection
    let services: DeviceServices
    /// Set when this view was opened from a meshcore://channel/<name>/<secret>
    /// link (see MeshCoreLinkImportView): offered once for confirmation,
    /// then joined the same way tapping "Join a Private Channel" and
    /// submitting would, so a tapped link doesn't require re-entering what
    /// it already carried.
    var pendingJoin: (name: String, secret: Data)?
    @State private var confirmingPendingJoin = false
    @State private var handledPendingJoin = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    private let actionToast = ActionToastCenter.shared
    @Query private var channels: [PersistedChannel]

    @State private var isBusy = false
    @State private var showingAddOptions = false
    @State private var errorText: String?
    @State private var qrChannel: PersistedChannel?
    @State private var editingChannel: PersistedChannel?
    @State private var editName = ""
    @State private var deletingChannel: PersistedChannel?
    /// Set once syncChannelsFromDevice() has actually heard back from the
    /// device; nil means no successful sync yet this session.
    @State private var lastSyncedUsedIndices: Set<UInt8>?
    /// Channels the device reports as configured that SwiftMesh hasn't
    /// mirrored locally yet — e.g. set up by another app, or already on
    /// the node before this app ever connected to it. Previously these
    /// were silently absorbed into `PersistedChannel` the moment they were
    /// seen; now they're offered here instead, so adding one is a
    /// deliberate choice rather than something that just appears.
    @State private var detectedChannels: [ChannelInfo] = []

    init(connection: DeviceConnection, services: DeviceServices, pendingJoin: (name: String, secret: Data)? = nil) {
        self.connection = connection
        self.services = services
        self.pendingJoin = pendingJoin
        let profileID = connection.profileID
        _channels = Query(filter: #Predicate<PersistedChannel> { $0.deviceProfileID == profileID }, sort: \.index)
    }

    /// Name, with the index and notification level under it, and one
    /// actions menu. The level picker, rename, QR and delete used to sit in
    /// the row side by side, which squeezed the picker's label into a
    /// one-letter-wide column.
    private func channelRow(_ channel: PersistedChannel) -> some View {
        let level = channel.notificationLevel
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(channel.name)
                HStack(spacing: 4) {
                    Text("Index \(channel.index)")
                    Text("·")
                    Image(systemName: level.rowSymbol)
                    Text(level.title)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Index \(channel.index), \(level.rowLabel)")
            }
            Spacer()
            Menu {
                channelActions(channel)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
            }
            .accessibilityLabel("Actions for \(channel.name)")
        }
        .contextMenu { channelActions(channel) }
        .swipeActions {
            Button("Delete", systemImage: "trash", role: .destructive) { deletingChannel = channel }
        }
    }

    @ViewBuilder
    private func channelActions(_ channel: PersistedChannel) -> some View {
        Picker(selection: Binding(
            get: { channel.notificationLevel },
            set: { level in
                channel.notificationLevel = level
                try? modelContext.save()
                actionToast.show(level.confirmation(for: channel.name))
            }
        )) {
            ForEach(ConversationNotificationLevel.allCases) { level in
                Label(level.title, systemImage: level.systemImage).tag(level)
            }
        } label: {
            Label("Notifications", systemImage: channel.notificationLevel.systemImage)
        }
        .pickerStyle(.menu)
        Button("Rename", systemImage: "pencil") {
            editName = channel.name
            editingChannel = channel
        }
        Button("Show QR Code", systemImage: "qrcode") { qrChannel = channel }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { deletingChannel = channel }
    }

    var body: some View {
        NavigationStack {
            List {
                // Add Channel leads the list: on a device with several
                // channels the primary action used to sit below the fold.
                Section {
                    Button(isBusy ? "Working…" : "Add Channel") { showingAddOptions = true }
                        .disabled(isBusy)
                    if let errorText {
                        Text(errorText).font(.caption).foregroundStyle(Color.accessibleError)
                    }
                }
                Section("Your channels") {
                    ForEach(channels) { channel in
                        channelRow(channel)
                    }
                }
                if !detectedChannels.isEmpty {
                    Section("Detected on This Device") {
                        ForEach(detectedChannels, id: \.index) { info in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(info.name)
                                    Text("Index \(info.index)").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Add") { addDetected(info) }
                                    .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                }
            }
            .actionToastSurface()
            .navigationTitle("Channels")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .sheet(item: $qrChannel) { channel in
                ChannelQRView(channel: channel)
            }
            .sheet(isPresented: $showingAddOptions) {
                ChannelAddOptionsView { name, secret in
                    Task { await joinOrCreate(name: name, secret: secret) }
                }
            }
            .alert("Rename Channel", isPresented: Binding(
                get: { editingChannel != nil },
                set: { if !$0 { editingChannel = nil } }
            )) {
                TextField("Channel name", text: $editName)
                Button("Cancel", role: .cancel) { editingChannel = nil }
                Button("Save") {
                    if let channel = editingChannel {
                        Task { await rename(channel, to: editName) }
                    }
                    editingChannel = nil
                }
                .disabled(editName.isEmpty)
            } message: {
                // See secretPreservedAcrossRename: only a name-derived
                // (hashtag) key changes; a private key is kept.
                if let editingChannel, case .deriveFromName = Self.secretPreservedAcrossRename(editingChannel) {
                    Text("This channel's key is derived from its name, so renaming joins a different channel. Existing members need to rename to match.")
                } else {
                    Text("Only the local label changes. The channel's private key is kept, so you stay in the same channel.")
                }
            }
            .alert("Delete Channel?", isPresented: Binding(
                get: { deletingChannel != nil },
                set: { if !$0 { deletingChannel = nil } }
            )) {
                Button("Cancel", role: .cancel) { deletingChannel = nil }
                Button("Delete", role: .destructive) {
                    if let channel = deletingChannel {
                        Task { await delete(channel) }
                    }
                    deletingChannel = nil
                }
            } message: {
                Text("This clears the channel slot on the device. Anyone still on it won't be able to reach you here anymore.")
            }
            .task { await syncChannelsFromDevice() }
            // A channel link can come from any app or web page, so it asks
            // first (contact links already did). It used to write the
            // channel to the node immediately, using up a slot with a name
            // and key chosen by whoever made the link.
            .onAppear { if pendingJoin != nil && !handledPendingJoin { confirmingPendingJoin = true } }
            .alert("Join \"\(pendingJoin?.name ?? "")\"?", isPresented: $confirmingPendingJoin) {
                Button("Cancel", role: .cancel) { handledPendingJoin = true }
                Button("Join") {
                    handledPendingJoin = true
                    guard let pendingJoin else { return }
                    Task { await joinOrCreate(name: pendingJoin.name, secret: .explicit(pendingJoin.secret), action: "Join Channel") }
                }
            } message: {
                Text("This adds the channel to \(connection.displayName) using a free channel slot. Only join channels from people you trust: anyone with the link can read and post on it.")
            }
        }
        #if os(macOS)
        // See DeviceScannerView: a List-rooted sheet with no explicit size
        // renders with ~zero height on macOS (confirmed live) instead of
        // sizing itself sensibly. Same fix here.
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    /// Reads the device's actual channel table (indices 0..<8) and mirrors
    /// any slot SwiftMesh doesn't already know about into `PersistedChannel`.
    ///
    /// Without this, joinOrCreate()'s "lowest free index" was computed from
    /// *local* records only — which start out empty for a node this app has
    /// never configured channels on before, even though the node itself
    /// almost always already has one (the default "Public" channel most
    /// MeshCore firmware ships pre-configured at index 0). Confirmed live:
    /// on a node with an existing Public channel at index 0 that this app
    /// had never synced, joinOrCreate() picked index 0 as "free" and
    /// overwrote that real, already-in-use channel with a new name/secret —
    /// silently knocking the node off whatever public traffic it was
    /// already receiving there.
    /// Returns the full set of indices now known to be in use (local +
    /// whatever the device just reported), since `channels` (a `@Query`)
    /// isn't guaranteed to reflect a save from earlier in this same
    /// function call by the time the caller reads it.
    @discardableResult
    private func syncChannelsFromDevice() async -> Set<UInt8> {
        var usedIndices = Set(channels.map(\.index))
        guard let session = connection.currentSession else { return usedIndices }
        let result: (received: [ChannelInfo], missing: [UInt8])
        do {
            result = try await session.getChannels(indices: Array(slotRange))
        } catch {
            bleLog("ChannelsManageView: getChannels() failed: \(error)")
            return usedIndices
        }
        var didChange = false
        for info in result.received where !Self.isEmptySlot(info) {
            usedIndices.insert(info.index)
            let id = "\(connection.profileID):\(info.index)"
            if let existing = channels.first(where: { $0.id == id }) {
                // The device is the source of truth: if this slot was
                // reconfigured elsewhere (another app, or the node itself),
                // correct the local mirror instead of showing a stale name.
                if existing.name != info.name || existing.secretHex != info.secret.hexString {
                    existing.name = info.name
                    existing.secretHex = info.secret.hexString
                    didChange = true
                }
                continue
            }
            // A real channel the device already has configured, but not
            // yet mirrored locally — surface it for the user to add
            // explicitly instead of inserting it here.
            if !detectedChannels.contains(where: { $0.index == info.index }) {
                detectedChannels.append(info)
            }
        }
        if didChange { try? modelContext.save() }
        lastSyncedUsedIndices = usedIndices
        return usedIndices
    }

    /// Mirrors a detected-but-not-yet-added channel into `PersistedChannel`
    /// — the explicit counterpart to what `syncChannelsFromDevice()` used
    /// to do silently for every unrecognized slot it saw.
    private func addDetected(_ info: ChannelInfo) {
        mirror(info)
        detectedChannels.removeAll { $0.index == info.index }
        actionToast.show("Channel added")
    }

    /// Finds the lowest free slot and writes `name`/`secret` to it — shared
    /// by every "Add Channel" option (Create Private, Join Hashtag, Join
    /// Private with a manual key); they differ only in how `secret` is
    /// produced, not in how a slot is found and claimed.
    private func joinOrCreate(name: String, secret: ChannelSecret, action: String = "Join / Create") async {
        await withConnectionRetry(action: action) {
            guard let session = connection.currentSession else { throw MeshTransportError.notConnected }
            // Never assume a slot is free from local records alone (that's
            // how this app once overwrote a node's real "Public" channel).
            // But a full 8-slot sync is 8 read round-trips, which on a link
            // that drops every few seconds never left room for the write.
            // Middle ground: pick the lowest slot we don't already know to
            // be occupied, confirm with ONE read that the device agrees it's
            // empty, and only then write. If the device says it's taken,
            // mirror that locally and move on to the next slot.
            var known = Set(channels.map(\.index)).union(lastSyncedUsedIndices ?? [])
            while true {
                guard let candidate = slotRange.first(where: { !known.contains($0) }) else {
                    throw ChannelError.allSlotsInUse
                }
                let info = try await session.getChannel(index: candidate)
                if Self.isEmptySlot(info) {
                    try await writeChannel(index: candidate, name: name, secret: secret)
                    return
                }
                mirror(info)
                detectedChannels.removeAll { $0.index == info.index }
                known.insert(candidate)
            }
        }
        if errorText == nil {
            actionToast.show("Channel added")
        }
    }

    /// The channel slots this node actually has. The device reports this in
    /// its capabilities (`maxChannels`); the old hard-coded 8 was wrong for
    /// real hardware — the node under test had more channels than that.
    private var slotRange: Range<UInt8> {
        let reported = connection.deviceInfo?.maxChannels ?? 0
        let count = reported > 0 ? min(reported, Int(UInt8.max)) : 8
        return UInt8(0)..<UInt8(count)
    }

    /// A slot is only considered free if the device reports it with no name
    /// AND no key material — a blank name alone isn't proof (a channel could
    /// conceivably carry a key with an empty label), and creating on top of
    /// something that's in use is the one mistake this flow must never make.
    private static func isEmptySlot(_ info: ChannelInfo) -> Bool {
        info.name.isEmpty && info.secret.allSatisfy { $0 == 0 }
    }

    /// Upserts one device-reported channel into the local mirror.
    private func mirror(_ info: ChannelInfo) {
        let id = "\(connection.profileID):\(info.index)"
        if let existing = channels.first(where: { $0.id == id }) {
            existing.name = info.name
            existing.secretHex = info.secret.hexString
        } else {
            modelContext.insert(PersistedChannel(
                deviceProfileID: connection.profileID,
                index: info.index,
                name: info.name,
                secretHex: info.secret.hexString
            ))
        }
        try? modelContext.save()
    }

    /// Reassigns an already-known channel slot to a new name, the
    /// counterpart to joinOrCreate() picking a *new* slot. Added after
    /// confirming live that there was previously no way to fix a channel
    /// slot this app (or a mistaken tap) had assigned incorrectly.
    ///
    /// The key is kept unless it was derived from the old name (hashtag
    /// channels), in which case the new name's derived key is the point of
    /// renaming. This used to always re-derive, which silently replaced a
    /// joined or random private key with a guessable one and dropped the
    /// user out of the real channel.
    private func rename(_ channel: PersistedChannel, to name: String) async {
        let secret = Self.secretPreservedAcrossRename(channel)
        await withConnectionRetry(action: "Rename") {
            try await writeChannel(index: channel.index, name: name, secret: secret)
        }
        // withConnectionRetry only ever surfaces failure (errorText); a
        // silent success here left no sign the device write actually
        // landed, unlike every other channel action in this view.
        if errorText == nil {
            actionToast.show("Channel renamed")
        }
    }

    /// Clears a channel slot back to empty on the device — the firmware has
    /// no dedicated "remove channel" op, so this writes an empty name with
    /// an all-zero secret, matching `isEmptySlot`'s own definition of
    /// "unused" (see its comment above: a blank name alone isn't proof,
    /// the secret has to be zeroed too).
    private func delete(_ channel: PersistedChannel) async {
        await withConnectionRetry(action: "Delete") {
            guard let session = connection.currentSession else { throw MeshTransportError.notConnected }
            try await session.setChannel(index: channel.index, name: "", secret: Data(repeating: 0, count: 16))
            // Only forget the channel once the node confirms the slot is
            // empty; otherwise keep showing what's still there.
            if let stored = try? await session.getChannel(index: channel.index), !Self.isEmptySlot(stored) {
                mirror(stored)
                throw ChannelError.notCleared
            }
            ChannelLocalCleanup.forget(channel, in: modelContext)
        }
        if errorText == nil {
            actionToast.show("Channel deleted")
        }
    }

    private enum ChannelError: LocalizedError {
        case allSlotsInUse
        case notCleared
        var errorDescription: String? {
            switch self {
            case .allSlotsInUse: "All of this node's channel slots are in use."
            case .notCleared: "The node still reports this channel after deleting it."
            }
        }
    }

    /// Runs a device write, waiting for the link to be up and retrying on
    /// connection-related failures for up to `budget`.
    ///
    /// Confirmed live against a real node whose BLE link dropped every few
    /// seconds: a one-shot attempt almost always landed in a gap, even when
    /// the UI had shown "Connected" moments earlier, because the write's
    /// own round-trip takes long enough to straddle the next drop. Reacting
    /// to the connection state directly here catches the connected window
    /// within a second instead of relying on the user's tap timing.
    private func withConnectionRetry(
        action: String,
        budget: Duration = .seconds(120),
        _ body: () async throws -> Void
    ) async {
        isBusy = true
        defer { isBusy = false }
        let deadline = ContinuousClock.now + budget
        var lastError: Error?
        while ContinuousClock.now < deadline {
            if connection.state != .connected || connection.currentSession == nil {
                errorText = "Waiting for the device to connect…"
                try? await Task.sleep(for: .milliseconds(250))
                continue
            }
            do {
                try await body()
                errorText = nil
                return
            } catch let error as ChannelError {
                errorText = error.localizedDescription
                return
            } catch {
                lastError = error
                errorText = "\(action) failed (\(error.userMessage)); retrying…"
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        errorText = "\(action) gave up after \(budget): \(lastError.map { "\($0)" } ?? "never connected")"
    }

    static func secretPreservedAcrossRename(_ channel: PersistedChannel) -> ChannelSecret {
        guard let current = Data(hexString: channel.secretHex), current.count == 16,
              current != ChannelSecret.deriveFromName.secretData(channelName: channel.name)
        else { return .deriveFromName }
        return .explicit(current)
    }

    /// Writes `name` to the device at `index` and mirrors it into the local
    /// `PersistedChannel` record (inserting one if this is a brand-new
    /// index, updating in place if a record for it already exists).
    /// No default secret on purpose: name-derived keys are public to anyone
    /// who knows the name, so every caller has to choose.
    private func writeChannel(index: UInt8, name: String, secret: ChannelSecret) async throws {
        guard let session = connection.currentSession else { throw MeshTransportError.notConnected }
        try await session.setChannel(index: index, name: name, secret: secret)
        // Mirror what the node now holds in that slot, not what was sent —
        // it answers the write with a bare OK and may truncate the name.
        if let stored = try? await session.getChannel(index: index), !Self.isEmptySlot(stored) {
            mirror(stored)
            return
        }
        let secretData = secret.secretData(channelName: name)
        let id = "\(connection.profileID):\(index)"
        if let existing = channels.first(where: { $0.id == id }) {
            existing.name = name
            existing.secretHex = secretData.hexString
        } else {
            modelContext.insert(PersistedChannel(
                deviceProfileID: connection.profileID,
                index: index,
                name: name,
                secretHex: secretData.hexString
            ))
        }
        try? modelContext.save()
    }
}
