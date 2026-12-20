//
//  RepeaterAdminView.swift
//  SwiftMesh
//
//  Login, CLI console, telemetry, and neighbours for a repeater or room
//  server contact. See RepeaterAdminService's header for the caveat on
//  "set radio params remotely" / "remote reboot" going through free-text
//  CLI commands whose exact grammar hasn't been checked against firmware.
//

import SwiftUI
import MeshCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct RepeaterAdminView: View {
    let connection: DeviceConnection
    let services: DeviceServices
    let contact: PersistedContact
    @Environment(\.dismiss) private var dismiss
    private let actionToast = ActionToastCenter.shared

    @State private var password = ""
    @State private var rememberPassword = false
    @State private var radioFrequency = ""
    @State private var radioBandwidth = ""
    @State private var radioSF = ""
    @State private var radioCR = ""
    @State private var radioTxPower = ""
    @State private var remoteRadioError: String?
    @State private var pendingRemoteRadioChange: RemoteRadioChange?
    @State private var showingRemoteRebootConfirm = false
    @State private var showAllReplies = false
    @State private var showLiveForSiriOnly = true
    @State private var showsLiveLog = false
    @State private var liveLogLimit = 30
    @State private var showingCLIConsole = false
    @State private var newRegionName = ""
    @State private var newRegionParent = ""
    @State private var regionPendingRemoval: String?
    /// Firmware v1.19 settings, created once logged in (see body's task).
    @State private var nodeSettings: RepeaterNodeSettings?
    @State private var nodeGPS: NodeGPSControls?

    private var admin: RepeaterAdminService { services.repeaterAdmin }

    var body: some View {
        NavigationStack {
                Form {
                Group {
                Section("Login", symbol: "lock.fill", tint: .blue) {
                    if admin.isLoggedIn(to: contact) {
                        Label("Logged in", systemImage: "checkmark.shield.fill").foregroundStyle(Color.accessibleSuccess)
                        if contactType == .room {
                            Text("Sending a keep-alive every 2 minutes to hold this session open.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Toggle("Save password for this repeater", isOn: $rememberPassword)
                        Button("Log Out") {
                            Task { beginBusy("Log Out"); await admin.logout(from: contact); showActionResult("Logged out") }
                        }
                    } else {
                        SecureField("Password", text: $password)
                        Toggle("Save password", isOn: $rememberPassword)
                        Button("Log In") {
                            Task {
                                beginBusy("Log In")
                                let loginSucceeded = await admin.login(
                                    to: contact,
                                    password: password,
                                    rememberPassword: rememberPassword
                                )
                                if !loginSucceeded && admin.lastLoginWasRejected {
                                    rememberPassword = false
                                }
                                showActionResult(loginSucceeded ? "Logged in" : "Log in")
                            }
                        }
                    }
                    if let error = admin.lastError {
                        Text(error).font(.caption).foregroundStyle(Color.accessibleError)
                    }
                }
                }

                // Status, telemetry, and neighbours are anonymous, public
                // queries in the underlying protocol (CMD_SEND_STATUS_REQ /
                // CMD_SEND_TELEMETRY_REQ / neighbours request) — none of
                // them touch the login/session state the package tracks.
                // This used to be nested inside `if admin.isLoggedIn`,
                // which meant you couldn't check a repeater's basic health
                // without knowing its admin password. Only the CLI console
                // and remote radio/reboot commands below actually need an
                // authenticated session (they go through sendCommand).
                Group {
                Section("Status & Telemetry", symbol: "waveform.path.ecg", tint: .green) {
                    Button("Check Link") {
                        Task { beginBusy("Check Link"); await admin.checkLink(to: contact, type: contactType); showActionResult("Link checked") }
                    }
                    .disabled(admin.isCheckingLink)
                    if let check = admin.lastLinkCheck {
                        LabeledContent("Replies", value: String(localized: "\(check.replies) of \(check.attempts) replied"))
                        if let roundTrip = check.averageRoundTrip {
                            LabeledContent("Round Trip", value: Duration.seconds(roundTrip).formatted(.units(allowed: [.seconds, .milliseconds], fractionalPart: .show(length: 1))))
                        }
                        if let rssi = check.repeaterHeardRSSI {
                            LabeledContent("It Hears You At", value: check.repeaterNoiseFloor.map { "\(rssi) dBm (\(rssi - $0) dB above noise)" } ?? "\(rssi) dBm")
                        }
                    }
                    Button("Request Status") {
                        Task { beginBusy("Request Status"); await admin.requestStatus(from: contact, type: contactType); showActionResult("Status received") }
                    }
                    if let status = admin.lastStatus {
                        LabeledContent("Battery", value: "\(status.battery) mV")
                        LabeledContent("Uptime", value: formattedDuration(status.uptime))
                        LabeledContent("Noise Floor", value: "\(status.noiseFloor) dBm")
                        LabeledContent("Queue", value: "\(status.txQueueLength)")
                    }
                    Button("Request Telemetry") {
                        Task { beginBusy("Request Telemetry"); await admin.requestTelemetry(from: contact); showActionResult("Telemetry received") }
                    }
                    if let telemetry = admin.lastTelemetry {
                        // Keyed by position, not channel: an LPP frame can
                        // legitimately carry several readings on the same
                        // channel number, and `id: \.channel` collapsed
                        // them into one row.
                        ForEach(Array(telemetry.dataPoints.enumerated()), id: \.offset) { _, point in
                            LabeledContent(point.typeName, value: point.formattedValue)
                        }
                    }
                    NavigationLink("Telemetry History") {
                        TelemetryHistoryView(title: contact.advertisedName, deviceProfileID: connection.profileID,
                                             nodeKeyPrefixHex: contact.publicKeyHex)
                    }
                }
                }

                Group {
                Section("Owner Info", symbol: "person.crop.square.fill", tint: .indigo) {
                    Button("Request Owner Info") {
                        Task { beginBusy("Request Owner Info"); await admin.requestOwnerInfo(from: contact); showActionResult("Owner information received") }
                    }
                    if let info = admin.lastOwnerInfo {
                        LabeledContent("Node Name", value: info.nodeName)
                        LabeledContent("Firmware", value: info.firmwareVersion)
                        if !info.ownerInfo.isEmpty {
                            LabeledContent("Owner", value: info.ownerInfo)
                        }
                    }
                }
                }

                Group {
                Section("Neighbours", symbol: "point.3.connected.trianglepath.dotted", tint: .teal) {
                    Button("Refresh Neighbours") { Task { beginBusy("Refresh Neighbours"); await admin.requestNeighbours(from: contact); showActionResult("Neighbours refreshed") } }
                    if !admin.lastNeighbours.isEmpty {
                        NavigationLink("Neighbours SNR Map") {
                            NeighbourSNRMapView(repeater: contact, neighbours: admin.lastNeighbours)
                        }
                    }
                    ForEach(admin.lastNeighbours, id: \.publicKeyPrefix) { neighbour in
                        HStack {
                            Text(neighbour.publicKeyPrefix.hexString)
                            Spacer()
                            Text("SNR \(neighbour.snr, specifier: "%.1f") · \(neighbour.secondsAgo)s ago")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                }

                regionsSection

                // Collapsed by default — the live log grows quickly and is
                // consulted rarely, so it should not push the admin controls
                // off screen.
                Section {
                    DisclosureGroup(isExpanded: $showsLiveLog) {
                        Toggle("Siri-relevant events only", isOn: $showLiveForSiriOnly)

                        if displayedLiveLogEntries.isEmpty {
                            Text("No live events yet.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("Entries", selection: $liveLogLimit) {
                                Text("10").tag(10)
                                Text("20").tag(20)
                                Text("30").tag(30)
                                Text("50").tag(50)
                            }
                            .pickerStyle(.segmented)

                            ForEach(displayedLiveLogEntries) { entry in
                                RepeaterLiveLogRow(
                                    sentAt: entry.sentAt,
                                    level: entry.level,
                                    text: entry.text
                                )
                            }
                        }
                    } label: {
                        LabeledContent("Live Mesh Log for Siri") {
                            if !showsLiveLog {
                                Text("\(displayedLiveLogEntries.count) entries")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if admin.isLoggedIn(to: contact) {
                    authenticatedAdminSections
                }
                }
                .formStyle(.grouped)
                // The v1.19 settings models are made once logged in, and
                // dropped on logout so a later login reads them fresh.
                .onChange(of: admin.isLoggedIn(to: contact), initial: true) { _, loggedIn in
                    guard loggedIn else {
                        nodeSettings = nil
                        nodeGPS = nil
                        return
                    }
                    let admin = admin, contact = contact
                    let run: @MainActor (String) async -> String? = { command in
                        await admin.runSettingCommand(command, on: contact)
                    }
                    nodeSettings = RepeaterNodeSettings(supportsReadOnlyPassword: contactType != .room, run: run)
                    nodeGPS = NodeGPSControls(supportsSetLocation: true, run: run)
                }
                .actionToastSurface()
                .navigationTitle("\(contact.advertisedName) Admin")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
                .task {
                    admin.prepare(for: contact)
                    let saved = admin.loadSavedPassword(for: contact)
                    if !saved.isEmpty {
                        password = saved
                        rememberPassword = true
                    }
                }
                .onChange(of: rememberPassword) { _, newValue in
                    // Restoring the toggle from a previously saved password
                    // is not a user action, so don't re-save or toast on
                    // every open. Compared by value: the old transient flag
                    // was already reset by the time onChange ran (it fires on
                    // the next update), so it never actually suppressed this.
                    if newValue, !password.isEmpty, password == admin.loadSavedPassword(for: contact) {
                        return
                    }
                    if newValue {
                        admin.setPasswordPersistence(password: password, for: contact, enabled: true)
                        actionToast.show("Password will be saved for this repeater")
                    } else {
                        admin.clearSavedPassword(for: contact)
                        actionToast.show("Saved repeater password removed")
                    }
                }
                .sheet(isPresented: $showingCLIConsole) {
                    RepeaterCLIConsoleView(services: services, contact: contact)
                }
        }
        #if os(macOS)
        // See DeviceScannerView: a List/Form-rooted sheet with no explicit
        // size can render with ~zero height on macOS instead of sizing
        // itself sensibly. Applying the same defensive fix here.
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    @ViewBuilder
    private var authenticatedAdminSections: some View {
        clockSection
        if let nodeSettings {
            RepeaterNodeSettingsSection(settings: nodeSettings)
        }
        if let nodeGPS {
            NodeGPSSection(gps: nodeGPS)
        }
        accessControlSection
        sensorStatisticsSection
        radioSettingsSection
        replyHistorySection
        cliConsoleSection
    }

    private var clockSection: some View {
        Section {
            Button("Set Clock From This Device") {
                Task {
                    beginBusy("Set Clock")
                    await admin.syncClock(of: contact)
                    showActionResult("Clock set")
                }
            }
            if let reply = admin.lastClockReply {
                LabeledContent("Repeater Clock", value: reply)
            }
        } header: {
            Text("Clock")
        } footer: {
            Text("A repeater with the wrong time can reject or mis-order messages. The firmware won't move its clock backwards; if it's ahead, it says so here.")
        }
    }

    /// Reading regions is anonymous; changing them needs an admin login.
    private var regionsSection: some View {
        Section {
            Button("Read Regions") {
                Task {
                    beginBusy("Read Regions")
                    await admin.requestRegions(from: contact)
                    showActionResult("Regions read")
                }
            }
            .disabled(admin.isWorkingOnRegions)
            if let regions = admin.lastRegions {
                if regions.isEmpty {
                    Text("No regions defined.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(regions, id: \.self) { region in
                    HStack {
                        Text(region)
                        if region.hasPrefix("$") {
                            Text("Private").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if admin.isLoggedIn(to: contact) {
                            Button("Remove", systemImage: "minus.circle", role: .destructive) {
                                regionPendingRemoval = region
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .disabled(admin.isWorkingOnRegions)
                        }
                    }
                }
            }
            if admin.isLoggedIn(to: contact) {
                TextField("New region name", text: $newRegionName)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                TextField("Parent region (blank for top level)", text: $newRegionParent)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                Button("Add Region") {
                    Task {
                        beginBusy("Add Region")
                        let parent = newRegionParent.trimmingCharacters(in: .whitespacesAndNewlines)
                        await admin.addRegion(newRegionName, parent: parent.isEmpty ? nil : parent, to: contact)
                        if admin.lastError == nil { newRegionName = ""; newRegionParent = "" }
                        showActionResult("Region added")
                    }
                }
                .disabled(admin.isWorkingOnRegions || newRegionName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("Regions")
        } footer: {
            Text("Regions this repeater floods traffic for. Changes are saved on the repeater and the list is read back from it afterwards.")
        }
        .confirmationDialog(
            "Remove region \(regionPendingRemoval ?? "")?",
            isPresented: Binding(get: { regionPendingRemoval != nil }, set: { if !$0 { regionPendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove Region", role: .destructive) {
                guard let region = regionPendingRemoval else { return }
                Task {
                    beginBusy("Remove Region")
                    await admin.removeRegion(region, from: contact)
                    showActionResult("Region removed")
                }
            }
            Button("Cancel", role: .cancel) { regionPendingRemoval = nil }
        } message: {
            Text("The repeater stops flooding traffic for this region. A region that still has child regions can't be removed.")
        }
    }

    private var accessControlSection: some View {
        Section("Access Control List", symbol: "person.badge.key.fill", tint: .orange) {
            Button("Refresh ACL") {
                Task {
                    beginBusy("Refresh ACL")
                    await admin.requestACL(from: contact)
                    showActionResult("Access list refreshed")
                }
            }
            ForEach(admin.lastACL, id: \.keyPrefix) { entry in
                RepeaterACLRow(
                    keyPrefix: entry.keyPrefix.hexString,
                    permissionBits: String(entry.permissions, radix: 2)
                )
            }
            if admin.lastACL.isEmpty {
                Text("No entries yet — tap Refresh ACL.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var sensorStatisticsSection: some View {
        Section("Sensor Stats (last 24h)", symbol: "thermometer.medium", tint: .orange) {
            Button("Refresh Min/Max/Avg") {
                Task { await refreshSensorStats() }
            }
            ForEach(admin.lastMMA, id: \.channel) { entry in
                RepeaterMMAEntryRow(
                    type: entry.type,
                    statistics: String(
                        format: "min %.1f · max %.1f · avg %.1f",
                        entry.min,
                        entry.max,
                        entry.avg
                    )
                )
            }
            if admin.lastMMA.isEmpty {
                Text("No entries yet — tap Refresh Min/Max/Avg.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var radioSettingsSection: some View {
        Section("Radio (remote — see header note)", symbol: "dot.radiowaves.left.and.right", tint: .cyan) {
            HStack {
                Button("Read Current Settings") {
                    Task {
                        // This one already had its own immediate feedback
                        // (the disabled state + ProgressView below, tied to
                        // admin.isLoadingSettings) — but confirmed live
                        // that wasn't enough once every OTHER button in
                        // this view started showing the same prominent
                        // "<action>…" toast banner; a small inline spinner
                        // read as "nothing happened" by comparison. Add it
                        // here too for consistency.
                        beginBusy("Read Current Settings")
                        await admin.readCurrentSettings(from: contact)
                        // Flow read values straight into the fields — hiding
                        // them behind the "Use values" button read as "the
                        // fields never populate" in real use.
                        if hasQueriedRadioSettings {
                            useQueriedRadioSettings()
                        } else {
                            showActionResult("Settings read")
                        }
                    }
                }
                .disabled(admin.isLoadingSettings)
                if admin.isLoadingSettings {
                    ProgressView().controlSize(.small)
                }
            }
            if let replySummary = admin.lastReplySummary {
                Text("Latest repeater reply: \(replySummary)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if hasQueriedRadioSettings {
                Button("Use values read from repeater", action: useQueriedRadioSettings)
                    .foregroundStyle(.blue)
            }
            LabeledTextField("Frequency MHz", text: $radioFrequency)
            LabeledTextField("Bandwidth kHz", text: $radioBandwidth)
            LabeledTextField("Spreading factor", text: $radioSF)
            LabeledTextField("Coding rate", text: $radioCR)
            LabeledTextField("TX power dBm", text: $radioTxPower)
            Button("Apply") { reviewRemoteRadioChange() }
            if let remoteRadioError {
                Text(remoteRadioError).font(.caption).foregroundStyle(Color.accessibleError)
            }
            Button("Reboot", role: .destructive) { showingRemoteRebootConfirm = true }
        }
        .alert("Apply to \(contact.advertisedName)?", isPresented: Binding(
            get: { pendingRemoteRadioChange != nil },
            set: { if !$0 { pendingRemoteRadioChange = nil } }
        )) {
            Button("Cancel", role: .cancel) { pendingRemoteRadioChange = nil }
            Button("Apply", role: .destructive) {
                if let change = pendingRemoteRadioChange {
                    Task { await applyRadioSettings(change) }
                }
                pendingRemoteRadioChange = nil
            }
        } message: {
            Text("\(pendingRemoteRadioChange?.summary ?? "")\n\nIf these don't match the rest of the mesh, this repeater drops off it and you won't be able to change it back over the air. A remote site may need a visit.")
        }
        .alert("Reboot \(contact.advertisedName)?", isPresented: $showingRemoteRebootConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Reboot", role: .destructive) {
                Task {
                    beginBusy("Reboot")
                    await admin.rebootRemotely(contact)
                    showActionResult("Reboot command sent")
                }
            }
        } message: {
            Text("The repeater stops relaying until it restarts.")
        }
    }

    private struct RemoteRadioChange {
        let radio: RadioSettings?
        let txPowerDBm: Int?
        var summary: String {
            if let radio {
                let radioPart = "\(radio.frequencyMHz) MHz, BW \(radio.bandwidthKHz) kHz, SF \(radio.spreadingFactor), CR \(radio.codingRate)"
                return txPowerDBm.map { "\(radioPart), TX \($0) dBm" } ?? radioPart
            }
            return txPowerDBm.map { "TX power \($0) dBm" } ?? ""
        }
    }

    /// Same range checks as the local radio settings (RadioSettingsValidator),
    /// plus a confirmation. The radio fields are all-or-nothing, TX power
    /// can be changed on its own, matching what setRadioRemotely accepts.
    private func reviewRemoteRadioChange() {
        let trimmed = [radioFrequency, radioBandwidth, radioSF, radioCR].map { $0.trimmingCharacters(in: .whitespaces) }
        let txText = radioTxPower.trimmingCharacters(in: .whitespaces)
        let changesRadio = trimmed.contains { !$0.isEmpty }
        guard changesRadio || !txText.isEmpty else {
            remoteRadioError = "Nothing to apply: fill in the radio fields, TX power, or both."
            return
        }
        var radio: RadioSettings?
        var tx: Int?
        if changesRadio {
            switch RadioSettingsValidator.validate(
                frequency: trimmed[0], bandwidth: trimmed[1], spreadingFactor: trimmed[2], codingRate: trimmed[3],
                txPower: txText.isEmpty ? "0" : txText, maxTxPowerDBm: nil
            ) {
            case let .success(settings):
                radio = settings
                tx = txText.isEmpty ? nil : settings.txPowerDBm
            case let .failure(error):
                remoteRadioError = error.message
                return
            }
        } else {
            guard let value = Int(txText),
                  (RadioSettingsValidator.minTxPowerDBm...RadioSettingsValidator.fallbackMaxTxPowerDBm).contains(value)
            else {
                remoteRadioError = "TX power must be \(RadioSettingsValidator.minTxPowerDBm) to \(RadioSettingsValidator.fallbackMaxTxPowerDBm) dBm."
                return
            }
            tx = value
        }
        remoteRadioError = nil
        pendingRemoteRadioChange = RemoteRadioChange(radio: radio, txPowerDBm: tx)
    }

    private var replyHistorySection: some View {
        Section("Raw Reply History (latest)", symbol: "clock.arrow.circlepath", tint: .gray) {
            Toggle("Show outgoing + incoming", isOn: $showAllReplies)
                .font(.caption)
            if displayedReplyEntries.isEmpty {
                Text("No replies yet. Use Send or Read Current Settings to capture traffic.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(displayedReplyEntries) { entry in
                    RepeaterRawReplyRow(
                        sentAt: entry.sentAt,
                        text: entry.text,
                        copy: { copyReply(entry.text) }
                    )
                }
            }
        }
    }

    // A Form section used to hold the whole CLI transcript, and a
    // ScrollViewReader wrapping the *entire admin Form* jumped the whole
    // screen to it on every new line (input scrolled with everything else,
    // and being mid-way through Radio Settings when a reply arrived meant
    // getting yanked down to the console). A dedicated full-screen view
    // gives the console its own scroll region with the input pinned at the
    // bottom, like an actual terminal, and leaves the rest of this Form
    // alone.
    private var cliConsoleSection: some View {
        Section("CLI Console", symbol: "terminal.fill", tint: .gray) {
            Button {
                showingCLIConsole = true
            } label: {
                Label(
                    admin.commandLog.isEmpty ? "Open Console" : "Open Console (\(admin.commandLog.count) lines)",
                    systemImage: "terminal"
                )
            }
        }
    }

    private var contactType: ContactType { ContactType(rawValue: contact.typeRawValue) ?? .repeater }

    private var hasQueriedRadioSettings: Bool {
        let settings = admin.lastQueriedRadioSettings
        return settings.frequencyMHz != nil ||
            settings.bandwidthKHz != nil ||
            settings.spreadingFactor != nil ||
            settings.codingRate != nil ||
            settings.txPowerDBm != nil
    }

    private func useQueriedRadioSettings() {
        let settings = admin.lastQueriedRadioSettings
        if let value = settings.frequencyMHz {
            radioFrequency = formatDouble(value)
        }
        if let value = settings.bandwidthKHz {
            radioBandwidth = formatDouble(value)
        }
        if let value = settings.spreadingFactor {
            radioSF = "\(value)"
        }
        if let value = settings.codingRate {
            radioCR = "\(value)"
        }
        if let value = settings.txPowerDBm {
            radioTxPower = "\(value)"
        }
        actionToast.show("Loaded values read from repeater")
    }

    private func copyReply(_ text: String) {
        copyToClipboard(text)
        actionToast.show("Reply copied")
    }

    private func copyToClipboard(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    private var repeaterPublicKeyPrefix: String {
        Data(hexString: contact.publicKeyHex)?.prefix(6).hexString ?? ""
    }

    private var siriRelevantEvents: [RepeaterAdminService.LiveLogEntry] {
        admin.liveLog.filter { entry in
            guard entry.sourcePublicKeyPrefix == repeaterPublicKeyPrefix else { return false }
            let level = entry.level.lowercased()
            let included: Set<String> = [
                "reply",
                "status",
                "telemetry",
                "ok",
                "error",
                "acknowledgement",
                "statusresponse",
                "telemetryresponse",
                "contactmessagereceived"
            ]
            return included.contains(level)
        }
    }

    private var displayedLiveLogEntries: [RepeaterAdminService.LiveLogEntry] {
        let repeaterLog = admin.liveLog.filter { $0.sourcePublicKeyPrefix == repeaterPublicKeyPrefix }
        let visibleEntries = showLiveForSiriOnly ? siriRelevantEvents : repeaterLog
        return Array(visibleEntries.sorted { $0.sentAt > $1.sentAt }.prefix(liveLogLimit))
    }

    private var displayedReplyEntries: [RepeaterAdminService.CommandLogEntry] {
        let entries = showAllReplies
            ? admin.commandLog
            : admin.commandLog.filter { !$0.isOutgoing }
        return Array(entries.suffix(20))
    }

    /// Formatter creation is expensive and this runs from `body` rows.
    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private func formattedDuration(_ seconds: UInt32) -> String {
        Self.durationFormatter.string(from: TimeInterval(seconds)) ?? "\(seconds)s"
    }

    private func formatDouble(_ value: Double) -> String {
        if value == value.rounded() {
            return String(format: "%.0f", value)
        }
        return String(format: "%.3f", value)
    }

    /// Radio/mesh round trips can take seconds over a lossy link; showing
    /// nothing at all until the reply lands read as "did my tap even
    /// register?" — confirmed live. Fires immediately on tap; showActionResult
    /// replaces this with the real outcome once the reply (or an error)
    /// actually comes back. Same pattern as DeviceTabView.beginBusy.
    private func beginBusy(_ action: String) {
        actionToast.show("\(action)…")
    }

    private func showActionResult(_ successMessage: String) {
        if let error = admin.lastError {
            actionToast.show("\(successMessage) failed: \(error)")
        } else if let reply = admin.lastReplySummary, !reply.isEmpty {
            actionToast.show(reply)
        } else {
            actionToast.show(successMessage)
        }
    }

    private func applyRadioSettings(_ change: RemoteRadioChange) async {
        beginBusy("Apply Radio Settings")
        await admin.setRadioRemotely(
            frequencyMHz: change.radio?.frequencyMHz,
            bandwidthKHz: change.radio?.bandwidthKHz,
            spreadingFactor: change.radio?.spreadingFactor,
            codingRate: change.radio?.codingRate,
            txPowerDBm: change.txPowerDBm,
            contact: contact
        )
        showActionResult("Radio settings sent")
    }

    private func refreshSensorStats() async {
        beginBusy("Refresh Min/Max/Avg")
        let end = Date.now
        let start = end.addingTimeInterval(-86_400)
        await admin.requestMMA(from: contact, start: start, end: end)
        showActionResult("Sensor statistics refreshed")
    }
}

private struct RepeaterLiveLogRow: View {
    let sentAt: Date
    let level: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(sentAt, style: .time)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(level)
                    .font(.caption)
                    .fontWeight(.medium)
                    .textCase(.uppercase)
                    .foregroundStyle(.teal)
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct RepeaterRawReplyRow: View {
    let sentAt: Date
    let text: String
    let copy: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            Text(sentAt, style: .time)
                .font(.caption2)
                .fontDesign(.monospaced)
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
                .textCase(.none)
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy Reply", systemImage: "doc.on.doc", action: copy)
        }
    }
}

private struct RepeaterACLRow: View {
    let keyPrefix: String
    let permissionBits: String

    var body: some View {
        HStack {
            Text(keyPrefix)
                .font(.system(.body, design: .monospaced))
            Spacer()
            Text("permissions: \(permissionBits)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct RepeaterMMAEntryRow: View {
    let type: String
    let statistics: String

    var body: some View {
        HStack {
            Text(type)
            Spacer()
            Text(statistics)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
