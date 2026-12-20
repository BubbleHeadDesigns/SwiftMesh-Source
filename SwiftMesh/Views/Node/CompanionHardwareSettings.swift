//
//  CompanionHardwareSettings.swift
//  SwiftMesh
//
//  Companion settings reached through its CLI (CMD_RUN_CLI_COMMAND, v1.18+),
//  added in firmware v1.19: the buzzer, a custom Bluetooth name, the
//  battery ADC multiplier and the display clock's time zone (now
//  fractional hours). Each is read on appear and hidden when the board or
//  firmware doesn't have it; every change is read back from the node and
//  shown as stored. Command and reply formats are from the v1.19.0
//  source (companion_radio/MyMesh.cpp).
//

import SwiftUI
import MeshCore

@MainActor
@Observable
final class CompanionHardwareSettings {
    private weak var connection: DeviceConnection?

    private(set) var buzzerOn: Bool?
    private(set) var bluetoothName: String?
    private(set) var adcMultiplier: Double?
    private(set) var timeZoneHours: Double?
    private(set) var hasLoaded = false
    private(set) var isWorking = false
    private(set) var lastResult: String?

    init(connection: DeviceConnection) {
        self.connection = connection
    }

    /// The node's reply, or nil when not connected, the firmware predates
    /// the companion CLI, or nothing came back.
    func run(_ command: String) async -> String? {
        guard let session = connection?.currentSession else { return nil }
        return try? await session.runCLICommand(command)
    }

    func load() async {
        isWorking = true
        defer { isWorking = false; hasLoaded = true }
        buzzerOn = await run("get buzzer").flatMap(NodeCLIReply.value).map { $0 == "on" }
        bluetoothName = await run("get ble.name").flatMap(NodeCLIReply.value)
        adcMultiplier = await run("get adc.multiplier").flatMap(NodeCLIReply.value).flatMap(Double.init)
        timeZoneHours = await run("get tz.offset").flatMap(NodeCLIReply.hours)
    }

    func setBuzzer(_ on: Bool) async { await perform("set buzzer \(on ? "on" : "off")") }

    /// Empty resets to the firmware default ("MeshCore-" plus the node name).
    func setBluetoothName(_ name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        await perform(trimmed.isEmpty ? "set ble.name" : "set ble.name \(trimmed)")
    }

    /// 0 means "use the board's default".
    func setADCMultiplier(_ value: Double) async {
        await perform("set adc.multiplier \(String(format: "%.3f", value))")
    }

    func setTimeZone(hours: Double) async {
        await perform("set tz.offset \(Self.hoursArgument(hours))")
    }

    static func hoursArgument(_ hours: Double) -> String {
        hours == hours.rounded() ? String(Int(hours)) : String(format: "%g", hours)
    }

    private func perform(_ command: String) async {
        isWorking = true
        lastResult = await run(command) ?? String(localized: "The node didn't reply.")
        isWorking = false
        await load()
    }
}

struct CompanionHardwareSection: View {
    @Bindable var settings: CompanionHardwareSettings
    @State private var bluetoothNameDraft = ""
    @State private var adcDraft = ""

    /// UTC-12 to UTC+14 in quarter hours, the firmware's accepted range.
    private static let timeZones: [Double] = stride(from: -12.0, through: 14.0, by: 0.25).map { $0 }

    var body: some View {
        Section {
            if !settings.hasLoaded {
                ProgressView()
            } else if settings.buzzerOn == nil && settings.bluetoothName == nil
                        && settings.adcMultiplier == nil && settings.timeZoneHours == nil {
                Text("This node doesn't report any of these settings. They need firmware v1.19 or later.")
                    .foregroundStyle(.secondary)
                Button("Check Again") { Task { await settings.load() } }
            }
            if let buzzerOn = settings.buzzerOn {
                Toggle("Buzzer", isOn: Binding(
                    get: { buzzerOn },
                    set: { on in Task { await settings.setBuzzer(on) } }
                ))
            }
            if let name = settings.bluetoothName {
                LabeledContent("Bluetooth Name", value: name)
                HStack {
                    TextField("New Bluetooth name", text: $bluetoothNameDraft)
                        .autocorrectionDisabled()
                    Button("Save") {
                        Task { await settings.setBluetoothName(bluetoothNameDraft); bluetoothNameDraft = "" }
                    }
                    .disabled(bluetoothNameDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Button("Reset to Default Name") { Task { await settings.setBluetoothName("") } }
            }
            if let multiplier = settings.adcMultiplier {
                LabeledContent("Battery Calibration", value: String(format: "%.3f", multiplier))
                HStack {
                    TextField("Multiplier (0 to 10)", text: $adcDraft)
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                    Button("Save") {
                        if let value = Double(adcDraft), (0...10).contains(value) {
                            Task { await settings.setADCMultiplier(value); adcDraft = "" }
                        }
                    }
                    .disabled(Double(adcDraft).map { !(0...10).contains($0) } ?? true)
                }
            }
            if let hours = settings.timeZoneHours {
                Picker("Display Time Zone", selection: Binding(
                    get: { hours },
                    set: { value in Task { await settings.setTimeZone(hours: value) } }
                )) {
                    ForEach(Self.timeZones, id: \.self) { value in
                        Text(Self.utcLabel(value)).tag(value)
                    }
                }
            }
            if let result = settings.lastResult {
                Text(result)
                    .font(.caption)
                    .foregroundStyle(NodeCLIReply.isError(result) ? Color.accessibleError : .secondary)
            }
        } header: {
            SettingsSectionHeader(title: "Hardware", symbol: "cpu.fill", tint: .gray)
        } footer: {
            Text("Firmware v1.19 and later. Settings this board doesn't have are hidden. A new Bluetooth name takes effect after a reboot; battery calibration 0 uses the board's default.")
        }
        .disabled(settings.isWorking)
        .task { if !settings.hasLoaded { await settings.load() } }
    }

    static func utcLabel(_ hours: Double) -> String {
        let sign = hours < 0 ? "−" : "+"
        let magnitude = abs(hours)
        let whole = Int(magnitude)
        let minutes = Int(((magnitude - Double(whole)) * 60).rounded())
        return minutes == 0 ? "UTC\(sign)\(whole)" : String(format: "UTC%@%d:%02d", sign, whole, minutes)
    }
}
