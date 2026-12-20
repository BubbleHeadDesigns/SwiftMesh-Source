//
//  DeviceTabView.swift
//  SwiftMesh
//
//  Connection status, own-node configuration (Phase 6), and security
//  (Phase 8) for the selected device.
//

import SwiftUI
import MeshCore

/// The groups the Device screen's sections are split into, shown as a
/// segmented control at the top so the long settings form isn't one scroll.
private enum DeviceSettingsGroup: String, CaseIterable, Identifiable {
    case status = "Status"
    case node = "Node"
    case radio = "Radio"
    case security = "Security"
    case advanced = "Advanced"

    var id: Self { self }
    // A switch of literals, not LocalizedStringKey(rawValue): the build only
    // extracts literal keys into the String Catalog, so a runtime lookup of
    // the raw value stayed English in every other language.
    var title: LocalizedStringKey {
        switch self {
        case .status: "Status"
        case .node: "Node"
        case .radio: "Radio"
        case .security: "Security"
        case .advanced: "Advanced"
        }
    }
}

struct DeviceTabView: View {
    let connection: DeviceConnection
    let services: DeviceServices
    @Environment(DeviceHub.self) private var hub
    private let actionToast = ActionToastCenter.shared

    // Lives here (not in a subview) so every field's @State below survives
    // switching groups.
    @State private var group: DeviceSettingsGroup = .status
    /// Firmware v1.19 companion settings over the companion CLI.
    @State private var companionHardware: CompanionHardwareSettings
    @State private var companionGPSControls: NodeGPSControls

    init(connection: DeviceConnection, services: DeviceServices) {
        self.connection = connection
        self.services = services
        let hardware = CompanionHardwareSettings(connection: connection)
        _companionHardware = State(initialValue: hardware)
        _companionGPSControls = State(initialValue: NodeGPSControls(supportsSetLocation: false) { command in
            await hardware.run(command)
        })
    }
    /// Settings, device switching and connect/disconnect, where the status
    /// strip that normally holds them isn't shown (iPhone Duo).
    @Environment(\.connectionMenuButton) private var connectionMenuButton

    @State private var name = ""
    @State private var latitudeText = ""
    @State private var longitudeText = ""
    @State private var frequencyText = ""
    @State private var bandwidthText = ""
    @State private var spreadingFactorText = ""
    @State private var codingRateText = ""
    @State private var txPowerText = ""
    @State private var selectedRegionPresetID: String?
    @State private var radioValidationError: String?
    @State private var pendingRadioSettings: RadioSettings?
    @State private var advertisementIsFlood = false
    @State private var showingKeyExportWarning = false
    @State private var exportedKeyHex: String?
    @State private var isBusy = false
    @State private var actionError: String?
    @State private var showingOwnContactCard = false

    @State private var telemetryModeBase = 0
    @State private var telemetryModeLocation = 0
    @State private var telemetryModeEnvironment = 0
    @State private var selfTelemetry: TelemetryResponse?

    @State private var autoAddContacts = false
    @State private var autoAddRepeaters = false
    @State private var autoAddRoomServers = false
    @State private var autoAddSensors = false
    @State private var autoAddOverwriteOldest = false
    @State private var autoAddMaxHopsText = "0"

    @State private var remoteAccessPINText = ""
    #if os(iOS)
    @FocusState private var maxHopsFieldFocused: Bool
    #endif
    @State private var importKeyHexText = ""
    @State private var showingImportKeyWarning = false
    @State private var showingVerifySignature = false
    @State private var showingFactoryResetWarning = false
    @State private var showingRebootWarning = false
    @State private var pendingRemoval: DeviceConnection?

    @State private var signInputText = ""
    @State private var signedHex: String?

    @State private var deviceTime: Date?
    @State private var repeatFreqRanges: [FrequencyRange] = []
    @State private var clientRepeatEnabled = false
    @State private var manualAddContacts = false
    @State private var advertisementLocationPolicy = 0

    @State private var customVars: [String: String] = [:]
    @State private var newVarKey = ""
    @State private var newVarValue = ""

    @State private var rxDelayText = ""
    @State private var afText = ""
    @State private var pathHashMode = 0
    @State private var loadedPathHashMode = false
    @State private var showingChannels = false
    @State private var showingLocalCLI = false
    @State private var showingCompanionWiFi = false
    @State private var autoConnectOnLaunch = true
    @State private var floodScopeRegionText = ""
    @State private var sessionFloodScopeRegionText = ""
    @State private var currentFloodScope: DefaultFloodScope?
    private var companionGPS: LocationManager { LocationManager.shared }
    @State private var lastCompanionGPSUpdate: Date?
    @State private var companionGPSReceiverEnabled: Bool?
    @State private var hasPopulatedEditableFields = false
    @AppStorage(CompanionGPSPusher.autoUpdateEnabledKey) private var companionGPSAutoUpdateEnabled = false

    var body: some View {
        NavigationStack {
            applyingDeviceAlerts(to: Form {
                switch group {
                case .status:
                    Section("Status", symbol: "checkmark.seal.fill", tint: .green) {
                        LabeledContent("State", value: stateDescription)
                        if connection.reconnectAttempt > 0 {
                            LabeledContent("Reconnect attempts", value: "\(connection.reconnectAttempt)")
                        }
                        if let info = connection.deviceInfo {
                            LabeledContent("Model", value: info.model)
                            LabeledContent("Firmware", value: "\(info.version) (\(info.firmwareBuild))")
                        }
                        if let deviceTime {
                            LabeledContent("Device Clock", value: deviceTime.formatted())
                            Text("Shown in your local time zone. The node itself stores UTC epoch seconds — the mesh protocol's wire format — so timestamps stay comparable across the whole mesh.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let lastError = connection.lastError {
                            LabeledContent("Last error") {
                                Text(lastError).foregroundStyle(Color.accessibleError).font(.caption)
                            }
                        }
                        if let actionError {
                            // Every Save/Send button below discarded its
                            // service call's Bool result — confirmed live
                            // against a real (unstable) BLE link: a save
                            // attempted mid-disconnect just silently did
                            // nothing, with zero feedback that it hadn't
                            // taken effect. Now every one of them reports here.
                            LabeledContent("Action failed") {
                                Text(actionError).foregroundStyle(Color.accessibleError).font(.caption)
                            }
                        }
                    }

                    connectionSection

                    Section("Channels", symbol: "number", tint: .blue) {
                        Text("Add, join, rename, mute, or remove channels stored on this companion node.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Manage Channels", systemImage: "number") {
                            showingChannels = true
                        }
                        .disabled(connection.state != .connected)
                    }

                    maintenanceSection
                case .node:
                    Section("Identity", symbol: "person.text.rectangle.fill", tint: .indigo) {
                        TextField("Node name", text: $name)
                        Button("Save Name") {
                            Task { await saveName() }
                        }
                        .disabled(name.isEmpty || isBusy)
                        Button("Share My Contact Card", systemImage: "qrcode") {
                            showingOwnContactCard = true
                        }
                        .disabled(connection.selfInfo == nil)
                    }

                    Section("Location", symbol: "mappin.circle.fill", tint: .red) {
                        TextField("Latitude", text: $latitudeText)
                            #if os(iOS)
                            .keyboardType(.numbersAndPunctuation)
                            #endif
                        TextField("Longitude", text: $longitudeText)
                            #if os(iOS)
                            .keyboardType(.numbersAndPunctuation)
                            #endif
                        Button("Save Location") {
                            guard let lat = Double(latitudeText), let lon = Double(longitudeText) else {
                                actionError = "Save Location: latitude/longitude isn't a valid number."
                                return
                            }
                            Task { await saveLocation(latitude: lat, longitude: lon) }
                        }
                        .disabled(isBusy)
                    }

                    CompanionGPSSection(
                        receiverEnabled: companionGPSReceiverEnabled,
                        autoUpdateEnabled: companionGPSAutoUpdateEnabled,
                        telemetryModeLocation: $telemetryModeLocation,
                        advertisementLocationPolicy: $advertisementLocationPolicy,
                        isBusy: isBusy,
                        onReceiverToggle: setCompanionGPSReceiver,
                        onAutoUpdateToggle: setCompanionGPSAutoUpdate,
                        onUpdateNow: { updateCompanionGPS(force: true) },
                        onLocationChanged: { updateCompanionGPS() }
                    )

                    Section("Advertising", symbol: "megaphone.fill", tint: .orange) {
                        Text("Broadcasts this node's name and location to the mesh right now, instead of waiting for its next automatic advert.")
                            .font(.caption).foregroundStyle(.secondary)
                        Picker("Reach", selection: $advertisementIsFlood) {
                            Text("Direct (Zero-Hop)").tag(false)
                            Text("Flood").tag(true)
                        }
                        .pickerStyle(.segmented)
                        Text(advertisementIsFlood
                            ? "Relayed by every repeater that hears it, reaching the whole mesh — the wider-range option."
                            : "Heard only by nodes directly in radio range of this one — no repeater relays it further.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Send Advertisement Now") {
                            Task {
                                beginBusy("Send Advertisement Now")
                                report(await services.nodeConfig.sendManualAdvertisement(flood: advertisementIsFlood), as: "Send Advertisement Now")
                                isBusy = false
                            }
                        }
                        .disabled(isBusy)
                    }

                    autoAddSection
                case .radio:
                    Section("Radio", symbol: "dot.radiowaves.left.and.right", tint: .cyan) {
                        Picker("Region", selection: $selectedRegionPresetID) {
                            Text("Custom").tag(String?.none)
                            ForEach(RadioRegionPreset.all) { preset in
                                Text(preset.name).tag(String?.some(preset.id))
                            }
                        }
                        .onChange(of: selectedRegionPresetID) { _, newID in
                            applyRegionPreset(id: newID)
                        }
                        Text("Choosing a region fills in the fields below with that region's known-good radio settings; TX power isn't part of a preset and is left as-is. Selecting a region here doesn't save anything on its own — edit the fields if needed, then tap Save Radio Settings.")
                            .font(.caption).foregroundStyle(.secondary)
                        LabeledTextField("Frequency (MHz)", text: $frequencyText)
                        LabeledTextField("Bandwidth (kHz)", text: $bandwidthText)
                        LabeledTextField("Spreading factor", text: $spreadingFactorText)
                        LabeledTextField("Coding rate", text: $codingRateText)
                        LabeledTextField("TX power (dBm)", text: $txPowerText)
                        Button("Save Radio Settings") { reviewRadioSettings() }
                            .disabled(isBusy)
                        if let radioValidationError {
                            Text(radioValidationError).font(.caption).foregroundStyle(Color.accessibleError)
                        }
                    }

                    advancedRadioSection

                    Section("Client Repeat Mode", symbol: "repeat", tint: .teal) {
                        // The allowed-range list used to be shown with nothing
                        // to actually turn the feature on — setRadio() always
                        // passed clientRepeat: nil, so there was no code path
                        // that could enable it even though these ranges were
                        // readable. The toggle below is applied the next time
                        // you tap Save Radio Settings, alongside frequency/
                        // bandwidth/etc., since firmware sets it as part of the
                        // same radio configuration command. It's v9+ only:
                        // sending the byte to older firmware would grow the
                        // legacy 11-byte radio command to 12 bytes and can be
                        // rejected outright, so it's hidden (and never passed)
                        // below that.
                        if supportsClientRepeatMode {
                            Toggle("Enable Client Repeat Mode", isOn: $clientRepeatEnabled)
                        } else {
                            Text("Requires firmware v9 or later.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if repeatFreqRanges.isEmpty {
                            Button("Check Allowed Repeat Ranges") {
                                Task {
                                    // getRepeatFreq() returns nil on failure vs.
                                    // an empty (but non-nil) array when the
                                    // device genuinely reports no restrictions —
                                    // collapsing both to `?? []` left this
                                    // button looking like a no-op either way,
                                    // since it only shows while the result is
                                    // empty regardless of which case produced
                                    // that emptiness.
                                    let result = await services.nodeConfig.getRepeatFreq()
                                    repeatFreqRanges = result ?? []
                                    if result == nil {
                                        actionToast.show("Could not check repeat ranges — check the connection")
                                    } else if result?.isEmpty == true {
                                        actionToast.show("No repeat frequency restrictions reported")
                                    }
                                }
                            }
                        } else {
                            ForEach(repeatFreqRanges.indices, id: \.self) { index in
                                LabeledContent("Allowed Repeat Range", value: repeatFrequencyRangeText(repeatFreqRanges[index]))
                            }
                        }
                        Text("Applies with your next Save Radio Settings, above.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                case .security:
                    securitySection
                case .advanced:
                    CompanionHardwareSection(settings: companionHardware)
                    NodeGPSSection(gps: companionGPSControls)
                    telemetrySection

                    customVariablesSection

                    LiveMeshLogSection(diagnostics: diagnostics)
                }
            }
            .meshScreenBackground()
            .readableContentWidth()
            .scrollsToTopOnTabSelection(section: group)
            .keepsNavigationBarVisible()
            .formStyle(.grouped)
            .floatingBar(edge: .top) {
                Picker("Section", selection: $group) {
                    ForEach(DeviceSettingsGroup.allCases) { group in
                        Text(group.title).tag(group)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                // As wide as the rows below it (readableContentWidth).
                .frame(maxWidth: 720)
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            .refreshable {
                // Re-read the node itself, not just the info cached at
                // connect, so changes made elsewhere show up.
                await confirmFromNode()
            }
            .navigationTitle(connection.displayName)
            #if os(iOS)
            // See ChatsListView's identical fix — this NavigationStack sits
            // below the custom ConnectionStatusBar, so large-title mode
            // stacked a second block of vertical space under it.
            .navigationBarTitleDisplayMode(.inline)
            // The number pad has no Return key, so something outside the pad
            // must dismiss it. A keyboard toolbar attached to the one field
            // inside a lazily built Form row never reliably appeared, leaving
            // no way out. Attach it once to the whole form (works for every
            // field), and also let scrolling dismiss the keyboard.
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                if let connectionMenuButton {
                    ToolbarItem(placement: .primaryAction) { connectionMenuButton }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        maxHopsFieldFocused = false
                        UIApplication.shared.sendAction(
                            #selector(UIResponder.resignFirstResponder),
                            to: nil, from: nil, for: nil
                        )
                    }
                }
            }
            #endif
            .sheet(isPresented: $showingVerifySignature) {
                VerifySignatureView(deviceProfileID: connection.profileID)
            }
            .sheet(isPresented: $showingChannels) {
                ChannelsManageView(connection: connection, services: services)
            }
            .sheet(isPresented: $showingOwnContactCard) {
                OwnContactCardView(connection: connection)
            }
            .sheet(isPresented: $showingLocalCLI) {
                LocalNodeCLIConsoleView(services: services, nodeName: connection.displayName)
            }
            .sheet(isPresented: $showingCompanionWiFi) {
                CompanionWiFiSettingsView(cli: services.localNodeCLI, nodeName: connection.displayName)
            }
            .task {
                // .task re-runs every time the tab reappears. Seed the
                // editable fields only once, so switching tabs doesn't throw
                // away unsaved radio and auto-add edits.
                let isFirstPopulation = !hasPopulatedEditableFields
                hasPopulatedEditableFields = true
                await loadDeviceState(includesEditableFields: isFirstPopulation)
                if companionGPSAutoUpdateEnabled {
                    companionGPS.requestAuthorization()
                    companionGPS.startUpdating(reason: "companionGPS")
                }
            }
            .onChange(of: connection.selfInfo) { _, newValue in
                // Only the initial population matters here — once the user
                // starts editing, a later selfInfo refresh (e.g. from a
                // reconnect) must not clobber in-progress, unsaved edits.
                guard name.isEmpty, latitudeText.isEmpty, frequencyText.isEmpty else { return }
                populateFields(from: newValue)
            }
            .onChange(of: connection.deviceInfo?.pathHashMode) { _, newValue in
                populatePathHashMode(from: newValue)
            }
            .onChange(of: connection.deviceInfo?.clientRepeat) { _, newValue in
                // deviceInfo can populate after this view's .task already
                // ran (queryDevice() completes independently of selfInfo),
                // so the initial seed above can miss it — catch it here too.
                clientRepeatEnabled = newValue ?? clientRepeatEnabled
            }
            )
        }
    }

    /// Every Save/Send action's service call returns a `Bool` that used to
    /// be discarded (`_ = await ...`) at every call site — a failure (most
    /// commonly: not connected right now, confirmed live against a real
    /// unstable BLE link) gave no feedback at all. Centralizes reporting
    /// that back through `actionError`.
    private func report(_ success: Bool, as action: String) {
        actionError = success ? nil : "\(action) failed — check the connection and try again."
        // Both outcomes toast: the actionError row lives in the Status
        // section at the top of the form, so a failure was invisible when
        // the tapped control was further down — success slid a bar up,
        // failure showed nothing.
        actionToast.show(success ? "\(action) complete" : "\(action) failed — check the connection")
    }

    /// Marks the form busy and says so immediately. Radio round trips take
    /// seconds; graying every button with no acknowledgement read as
    /// breakage rather than progress.
    private func beginBusy(_ action: String) {
        isBusy = true
        actionToast.show("\(action)…")
    }

    /// Seeds the editable text fields from the device's current self-info.
    /// Without this, "Location" and "Radio" always showed as blank after
    /// connecting — not because nothing had loaded (the node name field
    /// right above them populated correctly), but because nothing ever
    /// wrote `selfInfo`'s location/radio values into those particular
    /// `@State` strings.
    /// v9+ firmware only (see the Client Repeat Mode section comment) —
    /// `firmwareVersion` defaults to 0 (unsupported) before the device has
    /// reported its capabilities.
    private var supportsClientRepeatMode: Bool {
        (connection.deviceInfo?.firmwareVersion ?? 0) >= 9
    }

    private func populateFields(from selfInfo: SelfInfo?) {
        guard let selfInfo else { return }
        name = selfInfo.name
        latitudeText = String(selfInfo.latitude)
        longitudeText = String(selfInfo.longitude)
        frequencyText = String(selfInfo.radioFrequency)
        bandwidthText = String(selfInfo.radioBandwidth)
        spreadingFactorText = String(selfInfo.radioSpreadingFactor)
        codingRateText = String(selfInfo.radioCodingRate)
        txPowerText = String(selfInfo.txPower)
        manualAddContacts = selfInfo.manualAddContacts
        advertisementLocationPolicy = Int(selfInfo.advertisementLocationPolicy)
        // The three telemetry pickers used to start at 0 regardless of what
        // the node reported, and "Save Telemetry Modes" writes all three —
        // so changing one mode silently reset the other two to Off.
        telemetryModeBase = Int(selfInfo.telemetryModeBase)
        telemetryModeLocation = Int(selfInfo.telemetryModeLocation)
        telemetryModeEnvironment = Int(selfInfo.telemetryModeEnvironment)
    }

    private func applyRegionPreset(id: String?) {
        guard let id else { return }

        for preset in RadioRegionPreset.all where preset.id == id {
            frequencyText = String(preset.frequencyMHz)
            bandwidthText = String(preset.bandwidthKHz)
            spreadingFactorText = String(preset.spreadingFactor)
            codingRateText = String(preset.codingRate)
            return
        }
    }

    /// Reads the node's settings into the form; on appear and on pull to
    /// refresh.
    /// - Parameter includesEditableFields: Also reseed the editable fields
    ///   (radio, auto-add, ...). Off when the tab merely reappears, so
    ///   unsaved edits survive; on after a save or pull to refresh, where
    ///   the point is to show what the node actually stored.
    private func loadDeviceState(includesEditableFields: Bool = true, forcePathHashMode: Bool = false) async {
        if includesEditableFields {
            populateFields(from: connection.selfInfo)
            clientRepeatEnabled = connection.deviceInfo?.clientRepeat ?? false
            populatePathHashMode(from: connection.deviceInfo?.pathHashMode, force: forcePathHashMode)
            if let config = await services.nodeConfig.getAutoAdd() { populateAutoAdd(from: config) }
        }
        deviceTime = await services.nodeConfig.getTime()
        repeatFreqRanges = await services.nodeConfig.getRepeatFreq() ?? []
        customVars = await services.nodeConfig.getCustomVars() ?? [:]
        autoConnectOnLaunch = hub.autoConnectOnLaunch(for: connection)
        companionGPSReceiverEnabled = customVars["gps"].map { $0 == "1" }
        currentFloodScope = await services.nodeConfig.getDefaultFloodScope()
    }

    /// Validates first (the packet builder silently clamps out-of-range
    /// values, so "91.5" used to write 150 MHz and report success), then
    /// asks for confirmation showing exactly what will be written.
    private func reviewRadioSettings() {
        switch RadioSettingsValidator.validate(
            frequency: frequencyText, bandwidth: bandwidthText,
            spreadingFactor: spreadingFactorText, codingRate: codingRateText, txPower: txPowerText,
            maxTxPowerDBm: connection.selfInfo.map { Int($0.maxTxPower) }
        ) {
        case let .success(settings):
            radioValidationError = nil
            pendingRadioSettings = settings
        case let .failure(error):
            radioValidationError = error.message
        }
    }

    private func saveRadioSettings(_ settings: RadioSettings) async {
        beginBusy("Save Radio Settings")
        let radioSaved = await services.nodeConfig.setRadio(
            frequencyMHz: settings.frequencyMHz,
            bandwidthKHz: settings.bandwidthKHz,
            spreadingFactor: UInt8(settings.spreadingFactor),
            codingRate: UInt8(settings.codingRate),
            clientRepeat: supportsClientRepeatMode ? clientRepeatEnabled : nil
        )
        let powerSaved = await services.nodeConfig.setTxPower(Int8(settings.txPowerDBm))
        report(radioSaved && powerSaved, as: "Save Radio Settings")
        if radioSaved && powerSaved {
            await confirmFromNode()
            if let info = connection.selfInfo {
                var differences: [String] = []
                if abs(info.radioFrequency - settings.frequencyMHz) > 0.0005 { differences.append("\(info.radioFrequency) MHz") }
                if abs(info.radioBandwidth - settings.bandwidthKHz) > 0.05 { differences.append("\(info.radioBandwidth) kHz") }
                if Int(info.radioSpreadingFactor) != settings.spreadingFactor { differences.append("SF\(info.radioSpreadingFactor)") }
                if Int(info.radioCodingRate) != settings.codingRate { differences.append("CR \(info.radioCodingRate)") }
                if Int(info.txPower) != settings.txPowerDBm { differences.append("\(info.txPower) dBm") }
                flagMismatch("Save Radio Settings", differences)
            }
        }
        isBusy = false
    }

    private func saveTelemetryModes() async {
        beginBusy("Save Telemetry Modes")
        let baseSaved = await services.nodeConfig.setTelemetryModeBase(UInt8(telemetryModeBase))
        let locationSaved = await services.nodeConfig.setTelemetryModeLocation(UInt8(telemetryModeLocation))
        let environmentSaved = await services.nodeConfig.setTelemetryModeEnvironment(UInt8(telemetryModeEnvironment))
        report(baseSaved && locationSaved && environmentSaved, as: "Save Telemetry Modes")
        if baseSaved && locationSaved && environmentSaved {
            let wanted = [telemetryModeBase, telemetryModeLocation, telemetryModeEnvironment]
            await confirmFromNode()
            if [telemetryModeBase, telemetryModeLocation, telemetryModeEnvironment] != wanted {
                flagMismatch("Save Telemetry Modes", ["different modes (shown above)"])
            }
        }
        isBusy = false
    }

    private func repeatFrequencyRangeText(_ range: FrequencyRange) -> String {
        let lowerMHz = Double(range.lowerKHz) / 1_000
        let upperMHz = Double(range.upperKHz) / 1_000
        return "\(lowerMHz) – \(upperMHz) MHz"
    }


    private var sortedCustomVariables: [(key: String, value: String)] {
        customVars
            .filter { !$0.key.localizedCaseInsensitiveContains("gps") }
            .sorted { $0.key < $1.key }
    }

    private func setCustomVariable() async {
        let key = newVarKey
        let value = newVarValue
        beginBusy("Set Custom Variable")
        if await services.nodeConfig.setCustomVar(key: key, value: value) {
            customVars[key] = value
            newVarKey = ""
            newVarValue = ""
            report(true, as: "Set Custom Variable")
            await confirmFromNode()
            if customVars[key] != value {
                flagMismatch("Set Custom Variable", ["\(key) = \(customVars[key] ?? "unset")"])
            }
        } else {
            report(false, as: "Set Custom Variable")
        }
        isBusy = false
    }

    /// Saves manual approval (with the advert location policy, which the
    /// firmware sets in the same command) and the auto-add rules together.
    private func saveContactDiscovery() {
        // The firmware's own range for this byte: 0 = no limit, 1 = direct
        // neighbours only, N = up to N-1 hops, at most 64. Anything larger
        // used to be sent as-is.
        guard let maxHops = UInt8(autoAddMaxHopsText.trimmingCharacters(in: .whitespaces)), maxHops <= 64 else {
            actionError = "Save Contact Discovery: max hops must be a whole number from 0 to 64."
            return
        }

        let bitmask = Self.autoAddBitmask(
            contacts: autoAddContacts,
            repeaters: autoAddRepeaters,
            roomServers: autoAddRoomServers,
            sensors: autoAddSensors,
            overwriteOldest: autoAddOverwriteOldest
        )
        let configuration = AutoAddConfig(bitmask: bitmask, maxHops: maxHops)
        let manualAdd = manualAddContacts
        let locationPolicy = UInt8(advertisementLocationPolicy)
        Task {
            await performConfigurationAction("Save Contact Discovery") {
                // One combined policy write. Two back-to-back granular
                // setters each did a full read-modify-write, and the second
                // could snapshot a stale selfInfo that reverted the first —
                // manual approval "sometimes not persisting" was exactly
                // that race.
                let policySaved = await services.nodeConfig.setAdvertisementPolicy(
                    manualAdd: manualAdd,
                    locationPolicy: locationPolicy
                )
                let autoAddSaved = await services.nodeConfig.setAutoAdd(configuration)
                return policySaved && autoAddSaved
            }
        }
    }

    private func signWithNodeKey() async {
        let text = signInputText
        beginBusy("Sign With Node Key")
        if let signature = await services.nodeConfig.sign(Data(text.utf8)) {
            signedHex = signature.hexString
            report(true, as: "Sign With Node Key")
        } else {
            report(false, as: "Sign With Node Key")
        }
        isBusy = false
    }

    private func exportPrivateKey() async {
        exportedKeyHex = await services.nodeConfig.exportPrivateKey()?.hexString
        report(exportedKeyHex != nil, as: "Export Private Key")
    }

    private func importPrivateKey() {
        guard let key = Data(hexString: importKeyHexText) else {
            actionError = "Import Private Key: text isn't valid hex."
            return
        }
        Task { await importPrivateKey(key) }
    }

    private func importPrivateKey(_ key: Data) async {
        await performConfigurationAction("Import Private Key") {
            await services.nodeConfig.importPrivateKey(key)
        }
        importKeyHexText = ""
    }

    private func syncDeviceClock() async {
        beginBusy("Sync Device Clock")
        let saved = await services.nodeConfig.setTime(.now)
        report(saved, as: "Sync Device Clock")
        deviceTime = await services.nodeConfig.getTime()
        isBusy = false
    }

    private func saveName() async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        beginBusy("Save Name")
        let saved = await services.nodeConfig.setName(trimmed)
        report(saved, as: "Save Name")
        if saved {
            await confirmFromNode()
            if let stored = connection.selfInfo?.name, stored != trimmed {
                // e.g. the firmware truncating a long name.
                flagMismatch("Save Name", ["\"\(stored)\""])
            }
            // Propagate to the sidebar/profile immediately — the device list
            // used to keep showing the scan-time name until the profile was
            // removed and re-added.
            hub.rename(connection, to: trimmed)
        }
        isBusy = false
    }

    private func saveLocation(latitude: Double, longitude: Double) async {
        await performConfigurationAction("Save Location") {
            await services.nodeConfig.setLocation(latitude: latitude, longitude: longitude)
        }
    }

    private func setCompanionGPSAutoUpdate(_ enabled: Bool) {
        companionGPSAutoUpdateEnabled = enabled
        if enabled {
            companionGPS.requestAuthorization()
            companionGPS.startUpdating(reason: "companionGPS")
            updateCompanionGPS(force: true)
        } else {
            companionGPS.stopUpdating(reason: "companionGPS")
        }
        actionToast.show(enabled ? "Phone GPS updates enabled" : "Phone GPS updates disabled")
    }

    private func updateCompanionGPS(force: Bool = false) {
        guard companionGPSAutoUpdateEnabled || force,
              let coordinate = companionGPS.currentLocation else {
            return
        }
        Task {
            if force {
                // User tapped "Update Now" — full busy/toast treatment, same
                // as the manual Save Location button.
                await performConfigurationAction("Save Location") {
                    await CompanionGPSPusher.push(coordinate, profileID: connection.profileID, using: services.nodeConfig, force: true) ?? false
                }
            } else {
                // Automatic ticks are silent. This used to go through the
                // toasting path, so a "Save Location complete" banner slid
                // up roughly once a minute for as long as the Device tab was
                // alive with auto-update on.
                let result = await CompanionGPSPusher.push(coordinate, profileID: connection.profileID, using: services.nodeConfig)
                if result != nil { lastCompanionGPSUpdate = .now }
            }
        }
    }

    private func setCompanionGPSReceiver(_ enabled: Bool) {
        guard let previousValue = companionGPSReceiverEnabled else { return }
        companionGPSReceiverEnabled = enabled
        Task {
            beginBusy("Set GPS Receiver")
            let succeeded = await services.nodeConfig.setCompanionGPSEnabled(enabled)
            if succeeded {
                customVars["gps"] = enabled ? "1" : "0"
            } else {
                companionGPSReceiverEnabled = previousValue
            }
            report(succeeded, as: "Set GPS Receiver")
            if succeeded { await confirmFromNode() }
            isBusy = false
        }
    }

    private func saveTuning(rxDelay: UInt32, af: UInt32) async {
        // Write-only: the firmware has no command to read tuning back.
        await performConfigurationAction("Save Tuning", rereads: false) {
            await services.nodeConfig.setTuning(rxDelay: rxDelay, af: af)
        }
    }

    /// The firmware stores both values ×1000 (see the MeshCore parser for
    /// TuningParamsResponse: "RX delay base * 1000", "Airtime factor *
    /// 1000"). These used to be sent raw from fields labelled "RX Delay (µs)"
    /// and "Auto-Frequency Correction", so typing an airtime factor of 1
    /// stored 0.001.
    private func saveTuning() {
        let rx = Double(rxDelayText.trimmingCharacters(in: .whitespaces))
        let af = Double(afText.trimmingCharacters(in: .whitespaces))
        guard let rx, let af, rx.isFinite, af.isFinite, (0...100).contains(rx), (0...100).contains(af) else {
            actionError = "Save Tuning: enter decimal values from 0 to 100 (for example RX delay base 0, airtime factor 1)."
            actionToast.show("Save Tuning: values out of range")
            return
        }
        let rxScaled = UInt32((rx * 1000).rounded())
        let afScaled = UInt32((af * 1000).rounded())
        Task { await saveTuning(rxDelay: rxScaled, af: afScaled) }
    }

    private func savePathHashMode() async {
        let mode = UInt8(pathHashMode)
        await performConfigurationAction("Save Path Hash Mode") {
            await services.nodeConfig.setPathHashMode(mode)
        }
    }

    private func saveDefaultFloodScope() async {
        beginBusy("Save Default Flood Scope")
        let saved = await services.nodeConfig.setDefaultFloodScope(regionName: floodScopeRegionText)
        report(saved, as: "Save Default Flood Scope")
        currentFloodScope = await services.nodeConfig.getDefaultFloodScope()
        isBusy = false
    }

    private func applySessionFloodScope() async {
        beginBusy("Apply Session Flood Scope")
        let applied = await services.nodeConfig.setSessionFloodScope(regionName: sessionFloodScopeRegionText)
        report(applied, as: "Apply Session Flood Scope")
        isBusy = false
    }

    private func saveRemoteAccessPIN(_ pin: UInt32) async {
        // Write-only: the firmware doesn't report the PIN back.
        await performConfigurationAction("Save Remote Access PIN", rereads: false) {
            await services.nodeConfig.setRemoteAccessPIN(pin)
        }
    }

    private func rebootDevice() async {
        await performConfigurationAction("Reboot Device", rereads: false) {
            await services.nodeConfig.reboot()
        }
    }

    private func factoryResetDevice() async {
        await performConfigurationAction("Factory Reset", rereads: false) {
            await services.nodeConfig.factoryReset()
        }
    }

    /// - Parameter rereads: After a success, read the settings back from the
    ///   node (see `confirmFromNode`). Off for reboot/factory reset, which
    ///   drop the connection, and for write-only settings.
    private func performConfigurationAction(_ action: String, rereads: Bool = true, operation: () async -> Bool) async {
        beginBusy(action)
        let succeeded = await operation()
        report(succeeded, as: action)
        if succeeded, rereads { await confirmFromNode() }
        isBusy = false
    }

    /// Reads every setting on this screen back from the node after a
    /// change, so the form shows what the node actually stored rather than
    /// what was typed. The node answers most writes with a bare OK and may
    /// clamp or ignore a value; without this a save could report "complete"
    /// while the node kept something else, and the rest of the app kept
    /// using the info cached at connect until a reconnect.
    private func confirmFromNode() async {
        await connection.refreshNodeInfo()
        await loadDeviceState(forcePathHashMode: true)
    }

    /// After a re-read, says so if the node stored something other than
    /// what was sent. Leaves a failure message alone.
    private func flagMismatch(_ action: String, _ differences: [String]) {
        guard actionError == nil, !differences.isEmpty else { return }
        let message = "\(action): saved, but the node reports \(differences.joined(separator: ", "))."
        actionError = message
        actionToast.show(message)
    }

    private func requestSelfTelemetry() async {
        beginBusy("Refresh Telemetry")
        selfTelemetry = await services.nodeConfig.getSelfTelemetry()
        report(selfTelemetry != nil, as: "Refresh Telemetry")
        isBusy = false
    }

    /// The device reports the stored hash mode as a zero-based value: 0 is
    /// one byte, 1 is two bytes, and 2 is three bytes. Populate it only once
    /// so a reconnect cannot overwrite an unsaved choice in the picker.
    private func populatePathHashMode(from mode: UInt8?, force: Bool = false) {
        guard force || !loadedPathHashMode, let mode, mode <= 2 else { return }
        pathHashMode = Int(mode)
        loadedPathHashMode = true
    }

    private func populateAutoAdd(from config: AutoAddConfig) {
        autoAddOverwriteOldest = config.bitmask & AutoAddConfig.overwriteOldestBit != 0
        autoAddContacts = config.bitmask & AutoAddConfig.contactsBit != 0
        autoAddRepeaters = config.bitmask & AutoAddConfig.repeatersBit != 0
        autoAddRoomServers = config.bitmask & AutoAddConfig.roomServersBit != 0
        autoAddSensors = config.bitmask & AutoAddConfig.sensorsBit != 0
        autoAddMaxHopsText = String(config.maxHops)
    }

    /// Pulled out of the "Save Auto-Add" button's action for unit testing —
    /// the bitwise OR-ing of individual toggle state into `AutoAddConfig`'s
    /// wire-format bitmask is exactly the kind of off-by-one-bit bug that's
    /// easy to introduce silently and invisible in a screenshot.
    static func autoAddBitmask(contacts: Bool, repeaters: Bool, roomServers: Bool, sensors: Bool, overwriteOldest: Bool) -> UInt8 {
        var bitmask: UInt8 = 0
        if overwriteOldest { bitmask |= AutoAddConfig.overwriteOldestBit }
        if contacts { bitmask |= AutoAddConfig.contactsBit }
        if repeaters { bitmask |= AutoAddConfig.repeatersBit }
        if roomServers { bitmask |= AutoAddConfig.roomServersBit }
        if sensors { bitmask |= AutoAddConfig.sensorsBit }
        return bitmask
    }

    /// Telemetry mode is a raw 2-bit field (0-3) per category; the firmware
    /// doesn't document per-value semantics beyond "higher enables more",
    /// so this exposes the raw range rather than guessing friendly labels.
    @ViewBuilder
    static var telemetryModeOptions: some View {
        ForEach(0..<4) { value in Text("\(value)").tag(value) }
    }

    private var stateDescription: String {
        switch connection.state {
        case .disconnected: return "Disconnected"
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .reconnecting(attempt: let attempt): return "Reconnecting (attempt \(attempt))…"
        case .failed(let error):
            if connection.needsPairingRecovery {
                return "Failed: peer pairing lost"
            }
            return "Failed: \(error.userMessage)"
        }
    }

    private var diagnostics: DiagnosticsService { services.diagnostics }

    private func applyingDeviceAlerts<Content: View>(to content: Content) -> some View {
        content
            .alert("Export Private Key?", isPresented: $showingKeyExportWarning) {
                Button("Cancel", role: .cancel) {}
                Button("Export", role: .destructive) { Task { await exportPrivateKey() } }
            } message: {
                Text("This reveals your node's private key in plain text. Anyone who sees it can impersonate this node. Only export it to back it up somewhere secure.")
            }
            .alert("Import Private Key?", isPresented: $showingImportKeyWarning) {
                Button("Cancel", role: .cancel) {}
                Button("Import", role: .destructive) { importPrivateKey() }
            } message: {
                Text("This replaces your node's identity with the imported key. Every contact who knows this node's current public key will see it as a different node.")
            }
            .alert("Write Radio Settings?", isPresented: Binding(
                get: { pendingRadioSettings != nil },
                set: { if !$0 { pendingRadioSettings = nil } }
            )) {
                Button("Cancel", role: .cancel) { pendingRadioSettings = nil }
                Button("Write") {
                    if let settings = pendingRadioSettings {
                        Task { await saveRadioSettings(settings) }
                    }
                    pendingRadioSettings = nil
                }
            } message: {
                Text("\(pendingRadioSettings?.summary ?? "")\n\nEvery node you talk to must use the same frequency, bandwidth, spreading factor and coding rate. A mismatch takes this node off the mesh until it's changed back.")
            }
            .removeDeviceConfirmation($pendingRemoval)
            .alert("Reboot Device?", isPresented: $showingRebootWarning) {
                Button("Cancel", role: .cancel) {}
                Button("Reboot", role: .destructive) { Task { await rebootDevice() } }
            } message: {
                Text("The device will disconnect and restart. Reconnect once it's back up.")
            }
            .alert("Factory Reset?", isPresented: $showingFactoryResetWarning) {
                Button("Cancel", role: .cancel) {}
                Button("Reset", role: .destructive) { Task { await factoryResetDevice() } }
            } message: {
                Text("This erases all settings, contacts, and the node's identity on the device itself. This cannot be undone.")
            }
    }

    @ViewBuilder
    private var telemetrySection: some View {
        Section("Telemetry", symbol: "chart.xyaxis.line", tint: .purple) {
            Picker("Base", selection: $telemetryModeBase) { Self.telemetryModeOptions }
            Picker("Environment", selection: $telemetryModeEnvironment) { Self.telemetryModeOptions }
            Button("Save Telemetry Modes") { Task { await saveTelemetryModes() } }
                .disabled(isBusy)
            Button("Request Self Telemetry") { Task { await requestSelfTelemetry() } }
                .disabled(isBusy)
            if let selfTelemetry {
                // Positional ids — see RepeaterAdminView's telemetry list.
                ForEach(Array(selfTelemetry.dataPoints.enumerated()), id: \.offset) { _, point in
                    LabeledContent(point.typeName, value: point.formattedValue)
                }
            }
            if let publicKey = connection.selfInfo?.publicKey {
                NavigationLink("Telemetry History") {
                    TelemetryHistoryView(title: connection.displayName, deviceProfileID: connection.profileID,
                                         nodeKeyPrefixHex: publicKey.hexString)
                }
            }
        }
    }

    @ViewBuilder
    private var advancedRadioSection: some View {
        Section("Advanced Radio & Routing", symbol: "slider.horizontal.3", tint: .gray) {
            TextField("RX Delay Base (e.g. 0)", text: $rxDelayText)
            TextField("Airtime Factor (e.g. 1.0)", text: $afText)
            Button("Save Tuning") { saveTuning() }
                .disabled(isBusy || rxDelayText.isEmpty || afText.isEmpty)
            Text("Same values as the firmware's \"set rxdelay\" and \"set af\". The node's current values can't be read back here, so both fields must be filled in; leave them alone unless you know you need to change them.")
                .font(.caption2).foregroundStyle(.secondary)

            Picker("Path Hash Size (bytes)", selection: $pathHashMode) {
                Text("1").tag(0)
                Text("2").tag(1)
                Text("3").tag(2)
            }
            Button("Save Path Hash Mode") { Task { await savePathHashMode() } }
                .disabled(isBusy)

            if let currentFloodScope {
                LabeledContent("Default Flood Scope", value: currentFloodScope.name.isEmpty ? "Unscoped" : currentFloodScope.name)
            }
            TextField("Default flood region (empty = unscoped)", text: $floodScopeRegionText)
            Button("Save Default Flood Scope") { Task { await saveDefaultFloodScope() } }
                .disabled(isBusy)

            TextField("Session flood region (empty = saved default)", text: $sessionFloodScopeRegionText)
            Button("Apply Session Flood Scope") { Task { await applySessionFloodScope() } }
                .disabled(isBusy)
            Text("Applies only while this app remains connected. It lets you test a region without changing the node's saved default flood scope.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var customVariablesSection: some View {
        Section("Developer & Custom Variables", symbol: "hammer.fill", tint: .gray) {
            ForEach(sortedCustomVariables, id: \.key) { key, value in
                LabeledContent(key, value: value)
            }
            HStack {
                TextField("key", text: $newVarKey)
                TextField("value", text: $newVarValue)
                Button("Set") { Task { await setCustomVariable() } }
                    .disabled(newVarKey.isEmpty || isBusy)
            }
        }
    }

    @ViewBuilder
    private var autoAddSection: some View {
        // Manual approval and the auto-add rules decide together which newly
        // heard nodes join the contact list, so they live in one section.
        // They used to be on different tabs (Radio and Node), and with manual
        // approval off, nodes of a type not switched on here — or beyond Max
        // Hops, or with the list full — still landed in Pending Approval with
        // nothing explaining why (reported from device).
        Section("Contact Discovery", symbol: "person.crop.circle.badge.plus", tint: .orange) {
            // The firmware's rule (companion_radio MyMesh.cpp,
            // shouldAutoAddContactType): with manual add OFF it adds every
            // node type and never reads the per-type bits; the type bits
            // only take effect with manual add ON, auto-adding the checked
            // types and holding the rest for approval. This screen used to
            // present it the other way round — type switches live with
            // manual approval off, greyed out with it on — so switching a
            // type off did nothing (reported: room servers kept arriving).
            Picker("New Contacts", selection: $manualAddContacts) {
                Text("Add Every Node").tag(false)
                Text("Add Selected Types Only").tag(true)
            }
            Text(manualAddContacts
                 ? "Nodes of the types switched on below are added automatically. Every other newly heard node waits in Contacts › Pending Approval. Switch every type off to approve each one yourself."
                 : "Every newly heard node is added automatically, whatever its type. To leave out a type, such as room servers, choose Add Selected Types Only.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Group {
                Toggle("Chat Contacts", isOn: $autoAddContacts)
                Toggle("Repeaters", isOn: $autoAddRepeaters)
                Toggle("Room Servers", isOn: $autoAddRoomServers)
                Toggle("Sensors", isOn: $autoAddSensors)
            }
            // The node ignores the type switches unless it's adding
            // selected types only.
            .disabled(!manualAddContacts)
            Group {
                Toggle("Overwrite Oldest When Full", isOn: $autoAddOverwriteOldest)
                TextField("Max hops (0 = no limit)", text: $autoAddMaxHopsText)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    .focused($maxHopsFieldFocused)
                    // .numberPad has no Return key; its Done button lives in the
                    // form-level keyboard toolbar in `body`.
                    #endif
                Text("0 adds nodes from any distance, 1 only direct neighbours, and a higher number N adds nodes up to N − 1 hops away. The node accepts 0 to 64.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Save Contact Discovery") { saveContactDiscovery() }
                .disabled(isBusy)
        }
    }

    @ViewBuilder
    private var securitySection: some View {
        Section("Keys & Remote Access", symbol: "key.fill", tint: .gray) {
            Button("Node CLI") { showingLocalCLI = true }
                .disabled(connection.selfInfo == nil)
            Button("Companion Wi-Fi Settings", systemImage: "wifi") { showingCompanionWiFi = true }
                .disabled(connection.selfInfo == nil)
            Toggle("App Lock (Face ID / Touch ID)", isOn: Bindable(hub.appLock).isEnabled)
            SecureField("Remote Access PIN", text: $remoteAccessPINText)
                .keysFieldStyle()
            // Validate on tap instead of graying out: a disabled button next
            // to a borderless empty field read as "this whole section is
            // unavailable" (confirmed live on macOS, where grouped-Form
            // fields have no visible frame until focused).
            Button("Save Remote Access PIN") {
                guard !remoteAccessPINText.isEmpty else {
                    actionError = "Save Remote Access PIN: enter a PIN first."
                    return
                }
                guard let pin = UInt32(remoteAccessPINText) else {
                    actionError = "Save Remote Access PIN: PIN isn't a valid number."
                    return
                }
                Task { await saveRemoteAccessPIN(pin) }
            }
            .disabled(isBusy)
            Button("Export Private Key") { showingKeyExportWarning = true }
            if let exportedKeyHex {
                Text(exportedKeyHex).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                ShareLink(item: exportedKeyHex) {
                    Label("Share Key", systemImage: "square.and.arrow.up")
                }
            }
            TextField("Private key to import (hex)", text: $importKeyHexText)
                .keysFieldStyle()
                #if os(iOS)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                #endif
            Button("Import Private Key", role: .destructive) {
                guard !importKeyHexText.isEmpty else {
                    actionError = "Import Private Key: paste the key hex first."
                    return
                }
                showingImportKeyWarning = true
            }
            .disabled(isBusy)

            TextField("Text to sign", text: $signInputText, axis: .vertical)
                .keysFieldStyle()
            Button("Sign With Node Key") {
                guard !signInputText.isEmpty else {
                    actionError = "Sign With Node Key: enter the text to sign first."
                    return
                }
                Task { await signWithNodeKey() }
            }
            .disabled(isBusy)
            if let signedHex {
                Text(signedHex).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                ShareLink(item: signedHex) {
                    Label("Share Signature", systemImage: "square.and.arrow.up")
                }
            }
            Button("Verify a Signature…", systemImage: "checkmark.seal") {
                showingVerifySignature = true
            }
        }
    }

    @ViewBuilder
    private var maintenanceSection: some View {
        Section("Device Maintenance", symbol: "wrench.and.screwdriver.fill", tint: .gray) {
            Button("Sync Device Clock to Now") { Task { await syncDeviceClock() } }
                .disabled(isBusy)
            Button("Reboot Device", role: .destructive) { showingRebootWarning = true }
                .disabled(isBusy)
            Button("Factory Reset", role: .destructive) { showingFactoryResetWarning = true }
                .disabled(isBusy)
        }
    }

    @ViewBuilder
    private var connectionSection: some View {
        Section("Connection", symbol: "antenna.radiowaves.left.and.right", tint: .blue) {
            Toggle("Reconnect automatically when SwiftMesh opens", isOn: Binding(
                get: { autoConnectOnLaunch },
                set: { enabled in
                    autoConnectOnLaunch = enabled
                    hub.setAutoConnectOnLaunch(enabled, for: connection)
                    actionToast.show(enabled ? "Automatic connection enabled" : "Automatic connection disabled")
                }
            ))
            Text("Uses this saved device profile when the app launches. It does not connect while SwiftMesh is closed or in the background.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if connection.state == .disconnected {
                // Only one radio may be connected at a time, so connecting
                // here first disconnects whichever other saved device is
                // currently active (see DeviceHub.connect(_:)).
                Button("Connect") { hub.connect(connection) }
            } else {
                Button("Disconnect", role: .destructive) { Task { await connection.disconnect() } }
            }
            Button("Remove Device", role: .destructive) { pendingRemoval = connection }
        }
    }
}

/// Isolated into its own `View` so reading `companionGPS.currentLocation` (an
/// @Observable property on the shared LocationManager that ticks on every
/// GPS update) scopes SwiftUI's invalidation to just this section — not the
/// entire Device tab Form. It used to be a computed property inlined into
/// DeviceTabView's own body, which meant every GPS tick re-evaluated the
/// whole form (every section, every text field) regardless of whether
/// companion GPS auto-update was even on for this screen, since another
/// feature (e.g. the map) could be driving the same shared LocationManager.
/// Confirmed live: visible scroll stutter on the Device tab.
private struct CompanionGPSSection: View {
    let receiverEnabled: Bool?
    let autoUpdateEnabled: Bool
    @Binding var telemetryModeLocation: Int
    @Binding var advertisementLocationPolicy: Int
    let isBusy: Bool
    // @MainActor so they're Sendable, as Binding's setter requires.
    let onReceiverToggle: @MainActor (Bool) -> Void
    let onAutoUpdateToggle: @MainActor (Bool) -> Void
    let onUpdateNow: () -> Void
    let onLocationChanged: () -> Void

    private var companionGPS: LocationManager { LocationManager.shared }

    var body: some View {
        Section("Companion GPS", symbol: "location.fill", tint: .green) {
            if let receiverEnabled {
                Toggle("Companion GPS receiver", isOn: Binding(
                    get: { receiverEnabled },
                    set: onReceiverToggle
                ))
                .disabled(isBusy)
            } else {
                Text("This companion firmware does not report an onboard GPS receiver setting.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Toggle("Update companion from this device's GPS", isOn: Binding(
                get: { autoUpdateEnabled },
                set: onAutoUpdateToggle
            ))

            if let coordinate = companionGPS.currentLocation {
                LabeledContent("Phone location", value: String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude))
                Button("Update Companion Location Now", action: onUpdateNow)
                    .disabled(isBusy)
            } else if autoUpdateEnabled {
                Text("Waiting for a location fix from this device.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Picker("Location telemetry mode", selection: $telemetryModeLocation) {
                DeviceTabView.telemetryModeOptions
            }
            Picker("Location in advertisements", selection: $advertisementLocationPolicy) {
                DeviceTabView.telemetryModeOptions
            }

            Text("The receiver switch is shown when this companion reports GPS support. It saves the receiver setting to the companion independently from phone location updates, telemetry, and advertisement policy.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onChange(of: companionGPS.currentLocation?.latitude) { _, _ in
            onLocationChanged()
        }
    }
}

/// Isolated into its own `View` for the same reason as CompanionGPSSection
/// above: DiagnosticsService.eventLog is appended roughly every 250ms during
/// active mesh traffic (see DiagnosticsService.scheduleLogFlush), and reading
/// it from a computed property inlined into DeviceTabView's body forced the
/// entire Form to re-evaluate on every flush — confirmed live as scroll
/// stutter on the Device tab, even with the log collapsed, since the entry
/// count is still read to show "N entries" next to the disclosure group.
private struct LiveMeshLogSection: View {
    let diagnostics: DiagnosticsService

    @State private var showLiveForSiriOnly = true
    @State private var nodeLiveLogLimit = 30
    @State private var showsLiveLog = false

    var body: some View {
        // Collapsed by default: the log easily runs dozens of rows and is
        // rarely needed, so it should not consume the Device tab's space
        // unless explicitly opened.
        Section {
            DisclosureGroup(isExpanded: $showsLiveLog) {
                Toggle("Siri-relevant events only", isOn: $showLiveForSiriOnly)

                if visibleDiagnosticLines.isEmpty {
                    Text("No live events yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Entries", selection: $nodeLiveLogLimit) {
                        Text("10").tag(10)
                        Text("20").tag(20)
                        Text("30").tag(30)
                        Text("50").tag(50)
                    }
                    .pickerStyle(.segmented)

                    ForEach(Array(visibleDiagnosticLines.reversed().prefix(nodeLiveLogLimit).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            } label: {
                LabeledContent("Diagnostics & Live Log") {
                    if !showsLiveLog {
                        Text("\(visibleDiagnosticLines.count) entries")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var visibleDiagnosticLines: [String] {
        showLiveForSiriOnly ? siriRelevantDiagnosticEvents : diagnostics.eventLog
    }

    private var siriRelevantDiagnosticEvents: [String] {
        diagnostics.eventLog.filter { line in
            let level = line.lowercased()
            let included: Set<String> = [
                "status",
                "telemetry",
                "reply",
                "ok",
                "error",
                "ack",
                "acknowledgement",
                "ping",
                "trace",
                "discover"
            ]
            return included.contains(where: { level.contains($0) })
        }
    }
}

/// Grouped-Form text fields have no visible frame on macOS until focused,
/// which made the whole Keys & Remote Access section look disabled next to
/// its (legitimately) gated buttons. A bordered style restores the "you can
/// type here" affordance; iOS grouped forms already look fine.
private extension View {
    @ViewBuilder
    func keysFieldStyle() -> some View {
        #if os(macOS)
        self.textFieldStyle(.roundedBorder)
        #else
        self
        #endif
    }
}
