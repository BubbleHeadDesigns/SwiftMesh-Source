//
//  LocalNodeCLIService.swift
//  SwiftMesh
//
//  A CLI console for the DIRECTLY CONNECTED node, not a remote repeater.
//
//  The remote-repeater CLI (RepeaterAdminService) works by sending a
//  free-text command through `sendCommand(to:command:)` — but that's an
//  end-to-end encrypted mesh message addressed to a contact's shared key
//  material, which structurally cannot be self-addressed (confirmed live:
//  the firmware replies `ErrorCode.notFound`, since a node has no contact
//  entry for itself). There's no raw-CLI-passthrough opcode for the
//  directly connected device anywhere in the vendored MeshCore package —
//  the one documented hook for it (`TextType.cliData`) is dead, unwired
//  code with firmware on the other end that this library never talks to
//  that way.
//
//  MeshCore v1.18 adds a real extensible Companion CLI. This service uses it
//  when available, while retaining the typed-command fallback below for older
//  firmware that predates CMD_RUN_CLI_COMMAND.
//

import Foundation
import MeshCore

@MainActor
@Observable
final class LocalNodeCLIService {
    struct CommandLogEntry: Identifiable {
        let id = UUID()
        let text: String
        let isOutgoing: Bool
    }

    private(set) var commandLog: [CommandLogEntry] = []
    private weak var connection: DeviceConnection?

    func attach(connection: DeviceConnection) {
        self.connection = connection
    }

    func detach() {
        connection = nil
    }

    /// Commands whose argument is a secret. The console transcript (and the
    /// one-tap "recent command" chips built from it) used to keep e.g. the
    /// Wi-Fi password in plain text, even though the Wi-Fi screen promises
    /// it's never shown again.
    private static let secretCommandPrefixes = [
        "set wifi.pwd ", "set password ", "set guest.password ", "set admin.password ", "password ",
        "set ro.password "
    ]

    static func redactedForLog(_ command: String) -> String {
        let lower = command.lowercased()
        guard let prefix = secretCommandPrefixes.first(where: { lower.hasPrefix($0) }) else { return command }
        return String(command.prefix(prefix.count)) + "••••••"
    }

    @discardableResult
    func runCommand(_ rawText: String) async -> String {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        commandLog.append(CommandLogEntry(text: Self.redactedForLog(text), isOutgoing: true))
        let reply = await execute(text)
        commandLog.append(CommandLogEntry(text: reply, isOutgoing: false))
        return reply
    }

    private func execute(_ text: String) async -> String {
        guard let connection, let session = connection.currentSession else {
            return "Not connected."
        }
        do {
            return try await session.runCLICommand(text)
        } catch {
            // Pre-v1.18 firmware does not know CMD_RUN_CLI_COMMAND. Keep the
            // existing compatibility vocabulary for those devices.
        }
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        let verb = parts.first?.lowercased() ?? ""
        let rest = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""

        switch verb {
        case "help", "?":
            return Self.helpText
        case "ver", "version":
            guard let info = connection.deviceInfo else { return "Device info not loaded yet." }
            return "\(info.model) v\(info.version) (build \(info.firmwareBuild)) — \(info.maxContacts) contacts, \(info.maxChannels) channels"
        case "get":
            return await handleGet(rest, connection: connection, session: session)
        case "set":
            return await handleSet(rest, session: session)
        case "reboot":
            do { try await session.reboot(); return "Rebooting…" } catch { return "Failed: \(error.userMessage)" }
        case "advert":
            do {
                try await session.sendAdvertisement(flood: rest.lowercased() == "flood")
                return "Advertisement sent."
            } catch { return "Failed: \(error.userMessage)" }
        default:
            return "Unknown command: \(verb). Type 'help' for a list."
        }
    }

    private func handleGet(_ argument: String, connection: DeviceConnection, session: MeshCoreSession) async -> String {
        switch argument.lowercased() {
        case "radio":
            guard let selfInfo = connection.selfInfo else { return "Radio settings not loaded yet." }
            return "freq=\(selfInfo.radioFrequency) bw=\(selfInfo.radioBandwidth) sf=\(selfInfo.radioSpreadingFactor) cr=\(selfInfo.radioCodingRate) tx=\(selfInfo.txPower)dBm (max \(selfInfo.maxTxPower)dBm)"
        case "battery":
            do {
                let battery = try await session.getBattery()
                return "\(battery.level) mV"
            } catch { return "Failed: \(error.userMessage)" }
        case "stats":
            do {
                let core = try await session.getStatsCore()
                let radio = try await session.getStatsRadio()
                let packets = try await session.getStatsPackets()
                return """
                battery=\(core.batteryMV)mV uptime=\(core.uptimeSeconds)s errors=\(core.errors) queue=\(core.queueLength)
                noiseFloor=\(radio.noiseFloor)dBm lastRSSI=\(radio.lastRSSI)dBm lastSNR=\(radio.lastSNR)dB txAir=\(radio.txAirtimeSeconds)s rxAir=\(radio.rxAirtimeSeconds)s
                rx=\(packets.received) tx=\(packets.sent) floodTx=\(packets.floodTx) directTx=\(packets.directTx) floodRx=\(packets.floodRx)
                """
            } catch { return "Failed: \(error.userMessage)" }
        case "name":
            return connection.selfInfo?.name ?? connection.displayName
        case "time":
            do { return try await session.getTime().formatted() } catch { return "Failed: \(error.userMessage)" }
        case "":
            return "Usage: get radio | battery | stats | name | time"
        default:
            return "Unknown 'get' target: \(argument)"
        }
    }

    private func handleSet(_ argument: String, session: MeshCoreSession) async -> String {
        let parts = argument.split(separator: " ", maxSplits: 1).map(String.init)
        guard let target = parts.first?.lowercased() else {
            return "Usage: set name <name> | tx <dBm> | radio <freq>,<bw>,<sf>,<cr>"
        }
        let value = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        switch target {
        case "name":
            guard !value.isEmpty else { return "Usage: set name <name>" }
            do { try await session.setName(value); return "Name set to \(value)." } catch { return "Failed: \(error.userMessage)" }
        case "tx":
            guard let dBm = Int8(value) else { return "Usage: set tx <dBm> (whole number, e.g. 'set tx 22')" }
            do { try await session.setTxPower(dBm); return "TX power set to \(dBm) dBm." } catch { return "Failed: \(error.userMessage)" }
        case "radio":
            let fields = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count == 4,
                  let frequency = Double(fields[0]),
                  let bandwidth = Double(fields[1]),
                  let spreadingFactor = UInt8(fields[2]),
                  let codingRate = UInt8(fields[3])
            else {
                return "Usage: set radio <freqMHz>,<bwKHz>,<sf>,<cr> (e.g. 'set radio 910.525,62.5,7,8')"
            }
            do {
                try await session.setRadio(frequency: frequency, bandwidth: bandwidth, spreadingFactor: spreadingFactor, codingRate: codingRate, clientRepeat: nil)
                return "Radio set to \(frequency)MHz, \(bandwidth)kHz, SF\(spreadingFactor), CR\(codingRate)."
            } catch { return "Failed: \(error.userMessage)" }
        default:
            return "Unknown 'set' target: \(target)"
        }
    }

    /// Single source of truth for both `help`'s text output and the
    /// console view's autocomplete/reference sheet — one list each command
    /// is defined in exactly once. `insertionText` is what tapping a
    /// suggestion fills into the input: commands that take a required
    /// argument end with a trailing space so the cursor lands ready to type
    /// the value, rather than needing a second tap just to add that space.
    struct CommandReference: Identifiable {
        let usage: String
        let description: String
        let insertionText: String
        var id: String { usage }

        init(_ usage: String, _ description: String, insertionText: String? = nil) {
            self.usage = usage
            self.description = description
            self.insertionText = insertionText ?? usage
        }
    }

    static let commandReference: [CommandReference] = [
        CommandReference("help", "list commands"),
        CommandReference("ver", "firmware/model info"),
        CommandReference("get radio", "radio frequency/bandwidth/SF/CR/TX power"),
        CommandReference("get battery", "battery level in mV"),
        CommandReference("get stats", "core/radio/packet counters"),
        CommandReference("get name", "advertised node name"),
        CommandReference("get time", "device clock"),
        CommandReference("get tz.offset", "display clock UTC offset in hours, e.g. 5.5 (v1.18+)"),
        CommandReference("set tz.offset <hours>", "set display clock UTC offset in hours, -12 to 14; quarter hours from v1.19", insertionText: "set tz.offset "),
        CommandReference("get buzzer", "buzzer on or off, boards with a buzzer (v1.19+)"),
        CommandReference("set buzzer <on|off>", "turn the buzzer on or off (v1.19+)", insertionText: "set buzzer "),
        CommandReference("get ble.name", "Bluetooth name (v1.19+)"),
        CommandReference("set ble.name <name>", "custom Bluetooth name; no name resets it; reboot to apply (v1.19+)", insertionText: "set ble.name "),
        CommandReference("get adc.multiplier", "battery reading calibration (v1.19+)"),
        CommandReference("set adc.multiplier <0-10>", "battery calibration; 0 = board default (v1.19+)", insertionText: "set adc.multiplier "),
        CommandReference("get wifi.status", "Wi-Fi state and connection status (v1.18+)", insertionText: "get wifi.status"),
        CommandReference("get wifi.pwd", "read configured Wi-Fi password (v1.18+)", insertionText: "get wifi.pwd"),
        CommandReference("set wifi.ssid <name>", "set Wi-Fi network name (v1.18+)", insertionText: "set wifi.ssid "),
        CommandReference("set wifi.pwd <password>", "set Wi-Fi password (v1.18+)", insertionText: "set wifi.pwd "),
        CommandReference("set name <name>", "rename this node", insertionText: "set name "),
        CommandReference("set tx <dBm>", "set TX power", insertionText: "set tx "),
        CommandReference("set radio <freqMHz>,<bwKHz>,<sf>,<cr>", "set radio parameters", insertionText: "set radio "),
        CommandReference("advert", "send a (zero-hop) advertisement"),
        CommandReference("advert flood", "send a flood advertisement"),
        CommandReference("gps", "GPS state, activity, last fix and mode (v1.19+)"),
        CommandReference("gps on", "turn the GPS receiver on (v1.19+)"),
        CommandReference("gps off", "turn the GPS receiver off (v1.19+)"),
        CommandReference("gps period <0|30m|1h|1d>", "acquire periodically; 0 = continuous (v1.19+)", insertionText: "gps period "),
        CommandReference("gps once", "get one fix now; add -s to also set the clock (v1.19+)", insertionText: "gps once"),
        CommandReference("gps fix", "last fix and its age (v1.19+)"),
        CommandReference("gps sync", "set the clock from GPS time (v1.19+)"),
        CommandReference("gps firstfix <0..1d>", "give up on a first fix after this long (v1.19+)", insertionText: "gps firstfix "),
        CommandReference("gps fix_stats", "time-to-fix statistics (v1.19+)"),
        CommandReference("gps diag", "show GPS diagnostics (v1.18+)"),
        CommandReference("reboot", "reboot the device"),
        CommandReference("poweroff", "power off the device (v1.18+)"),
        CommandReference("shutdown", "power off the device (v1.18+)"),
    ]

    private static let helpText = "Commands:\n" + commandReference
        .map { "  \($0.usage)" + String(repeating: " ", count: max(1, 36 - $0.usage.count)) + $0.description }
        .joined(separator: "\n")
}
