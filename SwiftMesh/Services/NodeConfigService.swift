//
//  NodeConfigService.swift
//  SwiftMesh
//
//  Own-node configuration (Phase 6) — a thin, direct wrapper over
//  ConfigurationSessionOps/AdvertisingSessionOps. Nearly every field here
//  maps onto a real package call; only "advert interval" has no dedicated
//  setter in the vendored package (device-side timer, not exposed), so it
//  is omitted rather than faked. "BLE PIN pairing" is the OS-level
//  CoreBluetooth bonding prompt, handled automatically by the platform, not
//  app code — `setDevicePin` here is a different thing (the device's own
//  remote-access admin PIN) and is labelled accordingly in the UI.
//

import Foundation
import MeshCore

@MainActor
@Observable
final class NodeConfigService {
    private(set) var lastError: String?
    private var session: MeshCoreSession?

    func attach(session: MeshCoreSession) {
        self.session = session
    }

    func detach() {
        session = nil
    }

    func setName(_ name: String) async -> Bool { await run { try await $0.setName(name) } }

    func setLocation(latitude: Double, longitude: Double) async -> Bool {
        await run { try await $0.setCoordinates(latitude: latitude, longitude: longitude) }
    }

    func setTxPower(_ dBm: Int8) async -> Bool { await run { try await $0.setTxPower(dBm) } }

    /// `clientRepeat` (v9+ firmware) is what actually turns "client repeat
    /// mode" on/off — this previously always passed `nil`, which omits the
    /// field, so there was no way to enable the feature even though
    /// `getRepeatFreq()` below could read the allowed frequency ranges for
    /// it. Defaults to `nil` (leave as-is) so existing call sites that
    /// don't care about this setting are unaffected.
    func setRadio(
        frequencyMHz: Double, bandwidthKHz: Double, spreadingFactor: UInt8, codingRate: UInt8,
        clientRepeat: Bool? = nil
    ) async -> Bool {
        await run {
            try await $0.setRadio(
                frequency: frequencyMHz, bandwidth: bandwidthKHz,
                spreadingFactor: spreadingFactor, codingRate: codingRate, clientRepeat: clientRepeat
            )
        }
    }

    func setTime(_ date: Date) async -> Bool { await run { try await $0.setTime(date) } }

    /// The device's own remote-access admin PIN (distinct from BLE bonding).
    func setRemoteAccessPIN(_ pin: UInt32) async -> Bool { await run { try await $0.setDevicePin(pin) } }

    func setAutoAdd(_ config: AutoAddConfig) async -> Bool { await run { try await $0.setAutoAddConfig(config) } }
    func getAutoAdd() async -> AutoAddConfig? { await get { try await $0.getAutoAddConfig() } }

    func setTelemetryModeBase(_ mode: UInt8) async -> Bool { await run { try await $0.setTelemetryModeBase(mode) } }
    func setTelemetryModeLocation(_ mode: UInt8) async -> Bool { await run { try await $0.setTelemetryModeLocation(mode) } }
    func setTelemetryModeEnvironment(_ mode: UInt8) async -> Bool { await run { try await $0.setTelemetryModeEnvironment(mode) } }
    func getSelfTelemetry() async -> TelemetryResponse? { await get { try await $0.getSelfTelemetry() } }

    func sendManualAdvertisement(flood: Bool) async -> Bool { await run { try await $0.sendAdvertisement(flood: flood) } }

    func exportPrivateKey() async -> Data? { await get { try await $0.exportPrivateKey() } }
    func importPrivateKey(_ key: Data) async -> Bool { await run { try await $0.importPrivateKey(key) } }

    func factoryReset() async -> Bool { await run { try await $0.factoryReset() } }

    /// Signs arbitrary data with the device's own private key — lets the
    /// node prove authorship of some payload (e.g. text pasted from
    /// elsewhere) without exposing the key itself, unlike Export Private Key.
    ///
    /// One at a time: a signature is several commands (start, data chunks,
    /// finish) against a single signing buffer on the node, so two
    /// overlapping requests (the broker uplink reconnecting while Test
    /// Connection runs, say) interleave their chunks and both come back
    /// with signatures over the wrong bytes.
    func sign(_ data: Data) async -> Data? {
        let previous = signingTail
        let job = Task { () -> Data? in
            await previous?.value
            return await get { try await $0.sign(data) }
        }
        signingTail = Task { _ = await job.value }
        return await job.value
    }

    /// The most recent signing job; the next one waits for it.
    private var signingTail: Task<Void, Never>?
    func reboot() async -> Bool { await run { try await $0.reboot() } }

    func getTime() async -> Date? { await get { try await $0.getTime() } }

    func getRepeatFreq() async -> [FrequencyRange]? { await get { try await $0.getRepeatFreq() } }

    func setManualAddContacts(_ enabled: Bool) async -> Bool { await run { try await $0.setManualAddContacts(enabled) } }
    func setAdvertisementLocationPolicy(_ policy: UInt8) async -> Bool {
        await run { try await $0.setAdvertisementLocationPolicy(policy) }
    }
    /// One combined write — issuing the two granular setters back to back
    /// raced the firmware's selfInfo refresh and could revert each other
    /// (the "manual approval sometimes doesn't persist" bug).
    func setAdvertisementPolicy(manualAdd: Bool, locationPolicy: UInt8) async -> Bool {
        await run { try await $0.setAdvertisementPolicy(manualAddContacts: manualAdd, advertisementLocationPolicy: locationPolicy) }
    }

    func getCustomVars() async -> [String: String]? { await get { try await $0.getCustomVars() } }
    func setCustomVar(key: String, value: String) async -> Bool { await run { try await $0.setCustomVar(key: key, value: value) } }

    /// GPS-capable companion firmware exposes a `gps` custom variable:
    /// `1` enables the hardware receiver and `0` disables it. A missing
    /// variable means this particular companion build does not support the
    /// setting.
    func companionGPSEnabled() async -> Bool? {
        guard let variables = await getCustomVars(), let value = variables["gps"] else {
            return nil
        }
        return value == "1"
    }

    /// Persists the companion GPS receiver setting, then reads it back so a
    /// successful transport acknowledgement cannot be mistaken for a saved
    /// device setting.
    func setCompanionGPSEnabled(_ enabled: Bool) async -> Bool {
        guard await setCustomVar(key: "gps", value: enabled ? "1" : "0") else {
            return false
        }
        let actualValue = await companionGPSEnabled()
        return actualValue == enabled
    }

    func setTuning(rxDelay: UInt32, af: UInt32) async -> Bool { await run { try await $0.setTuning(rxDelay: rxDelay, af: af) } }
    func setPathHashMode(_ mode: UInt8) async -> Bool { await run { try await $0.setPathHashMode(mode) } }

    /// Empty `regionName` persists an unscoped (disabled) default flood
    /// scope, matching the package's own "empty name clears it" convention.
    func setDefaultFloodScope(regionName: String) async -> Bool {
        await run {
            if regionName.isEmpty {
                try await $0.setDefaultFloodScope(name: "", scope: .disabled)
            } else {
                try await $0.setDefaultFloodScope(name: regionName, scope: .region(regionName))
            }
        }
    }

    /// Applies a flood scope for this connected session only. It does not
    /// replace the device's saved default flood scope.
    func setSessionFloodScope(regionName: String) async -> Bool {
        await run {
            if regionName.isEmpty {
                try await $0.setFloodScope(.disabled)
            } else {
                try await $0.setFloodScope(.region(regionName))
            }
        }
    }

    func getDefaultFloodScope() async -> DefaultFloodScope? {
        guard let session else { return nil }
        do {
            let value = try await session.getDefaultFloodScope()
            lastError = nil
            return value
        } catch {
            lastError = error.userSentence
            return nil
        }
    }

    private func run(_ operation: @escaping (MeshCoreSession) async throws -> Void) async -> Bool {
        guard let session else { return false }
        do {
            try await operation(session)
            lastError = nil
            return true
        } catch {
            lastError = error.userSentence
            return false
        }
    }

    private func get<T>(_ operation: @escaping (MeshCoreSession) async throws -> T) async -> T? {
        guard let session else { return nil }
        do {
            let value = try await operation(session)
            lastError = nil
            return value
        } catch {
            lastError = error.userSentence
            return nil
        }
    }
}
