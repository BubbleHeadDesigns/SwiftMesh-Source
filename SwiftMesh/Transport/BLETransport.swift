//
//  BLETransport.swift
//  SwiftMesh
//
//  A CoreBluetooth-backed `MeshTransport`, per the MeshCore companion BLE
//  protocol: a single GATT service exposing the Nordic UART Service UUIDs,
//  one write characteristic (app -> firmware) and one notify characteristic
//  (firmware -> app). Each BLE write/notification is exactly one companion
//  protocol frame; there is no extra length-prefix framing at this layer
//  (unlike the USB-serial transport, which does frame with `>`/`<` markers).
//  See docs/companion_protocol.md in meshcore-dev/MeshCore for the wire
//  format this depends on.
//
//  NOTE: this is a first pass, written against the CoreBluetooth API surface
//  and cross-checked against Apple's documentation, but not yet compiled or
//  exercised against real hardware (this was authored outside Xcode). Treat
//  it as a solid starting point to validate against a real MeshCore node,
//  not as verified-working code.
//

import Foundation
@preconcurrency import CoreBluetooth
import MeshCore
import os
import OSLog

private let bleLogSubsystem = "dev.swiftmesh.mesh"
private let bleLogCategory = "BLE"
private let bleLogger = Logger(subsystem: bleLogSubsystem, category: bleLogCategory)

/// BLE connection diagnostics belong in unified logging. Mirroring every
/// line to stderr duplicates Xcode console work during a busy initial sync
/// and makes startup appear slower than the transport itself.
func bleLog(_ message: String) {
    bleLogger.info("\(message, privacy: .public)")
}

/// Pulls every `bleLog` line back out of the unified logging system for the
/// current process — connection state transitions (`DeviceConnection`),
/// raw CoreBluetooth connect/disconnect/restore events (`BLECentral`), and
/// `LocationManager` auth/failure lines all funnel through the one logger
/// above. `DiagnosticsService.exportLogText()` only captures `MeshEvent`s
/// dispatched by the *current* session, which goes silent for exactly the
/// span a BLE link is actually down — precisely the window a background-
/// disconnect bug report needs. Confirmed live: a tester's "Report a
/// Problem" submission had a 67-minute gap with nothing in the mesh event
/// log at all, and no way to tell whether `didDisconnectPeripheral` or
/// `willRestoreState` ever fired during it. `OSLogStore(scope:
/// .currentProcessIdentifier)` needs no special entitlement for reading
/// back the app's own process (unlike `.local()`, which is macOS-only and
/// requires an admin account) — see Apple's own doc on `local()`.
enum SystemLogExport {
    static func text() -> String {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else {
            return "(system log unavailable)"
        }
        let position = store.position(timeIntervalSinceLatestBoot: 0)
        guard let entries = try? store.getEntries(at: position) else {
            return "(system log unavailable)"
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        var lines: [String] = []
        for entry in entries {
            guard let logEntry = entry as? OSLogEntryLog,
                  logEntry.subsystem == bleLogSubsystem else { continue }
            lines.append("\(formatter.string(from: logEntry.date)) [\(logEntry.category)] \(logEntry.composedMessage)")
        }
        return lines.isEmpty ? "(no entries this launch)" : lines.joined(separator: "\n")
    }
}

enum MeshCoreBLE {
    /// Nordic UART Service.
    nonisolated(unsafe) static let serviceUUID = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    /// App -> firmware (write).
    nonisolated(unsafe) static let writeCharacteristicUUID = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    /// Firmware -> app (notify).
    nonisolated(unsafe) static let notifyCharacteristicUUID = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
}

/// A MeshCore node seen while scanning, before a connection is attempted.
public struct DiscoveredBLEDevice: Identifiable, Sendable, Hashable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public let lastSeen: Date
}

/// Errors specific to the BLE coordinator, separate from `MeshTransportError`
/// (which is what actually crosses the `MeshTransport` boundary).
enum BLECentralError: Error {
    case bluetoothUnavailable(CBManagerState)
    case connectFailed(Error?)
    case disconnectedWhileConnecting
    case connectTimedOut
}

/// CoreBluetooth may deliver restoration before or after profile loading.
/// A loaded store with no selected Bluetooth radio must decline every link.
enum BLERestorationPolicy {
    case awaitingProfiles
    case selected(UUID?)

    func accepts(_ id: UUID) -> Bool {
        switch self {
        case .awaitingProfiles: true
        case .selected(let target): target == id
        }
    }
}

/// App-wide CoreBluetooth coordinator: owns the single `CBCentralManager`,
/// scanning, and the connect/discover-services/discover-characteristics
/// dance for every peripheral. `BLETransport` (an `actor`, to satisfy
/// `MeshTransport`) delegates to this MainActor-isolated class rather than
/// touching CoreBluetooth directly, since `CBCentralManager`/`CBPeripheral`
/// are not `Sendable` and their delegate callbacks are not `async`.
///
/// One instance is shared for the app's lifetime (`BLECentral.shared`, used
/// by `DeviceHub`) so that multiple simultaneous device connections (Must:
/// "Multiple radios / devices") share one central manager, as CoreBluetooth
/// expects.
@MainActor
@Observable
public final class BLECentral: NSObject {
    public private(set) var bluetoothState: CBManagerState = .unknown
    public private(set) var isScanning = false
    public private(set) var discovered: [UUID: DiscoveredBLEDevice] = [:]

    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var connections: [UUID: PeripheralConnection] = [:]
    private var pendingConnects: [UUID: CheckedContinuation<PeripheralConnection, Error>] = [:]
    /// Peripherals the app wants kept connected. For these, an unexpected
    /// disconnect (out of range, node reboot, OS teardown) immediately
    /// queues a *pending* CoreBluetooth connect with no timeout. iOS keeps
    /// such a request outstanding indefinitely — including while the app is
    /// suspended — and wakes or relaunches the app when the node is back in
    /// range. The app's own backoff timers cannot do this: they do not run
    /// while suspended.
    private var keepAlive: Set<UUID> = []
    private var restorationPolicy = BLERestorationPolicy.awaitingProfiles
    /// Disconnects this app asked for itself; `didDisconnectPeripheral` must
    /// not treat these as a link loss.
    private var locallyCancelled: Set<UUID> = []
    /// Called when a link comes up with no connect attempt waiting on it
    /// (a pending reconnect completing, or a restored connection), so the
    /// owning `DeviceConnection` can start a session over it.
    private var linkHandlers: [UUID: @MainActor () -> Void] = [:]

    private let logger = Logger(subsystem: "dev.swiftmesh.mesh", category: "BLECentral")

    /// Created from `SwiftMeshApp.init`, i.e. during launch. State
    /// restoration only works if the central with the restore identifier is
    /// re-created immediately when iOS relaunches the app in the background;
    /// it used to be created inside DeviceHub, which only exists after the
    /// SwiftData store opens asynchronously and a window's content appears,
    /// neither of which is guaranteed during a background relaunch.
    public static let shared = BLECentral()

    override public init() {
        super.init()
        // A restoration identifier is what actually keeps a BLE link alive
        // across the app being suspended — `bluetooth-central` background
        // mode alone (already declared) only grants permission to run
        // Bluetooth code in the background, it doesn't by itself stop iOS
        // from tearing the connection down more aggressively once the app
        // suspends (e.g. shortly after the screen locks). Reported live:
        // the link dropped on lock even with the earlier
        // NotifyOnConnection/NotifyOnDisconnection fix (see `connect(to:)`)
        // in place — that fix addressed reliable *delivery* of the
        // connect/disconnect events, not whether the OS keeps the
        // connection itself alive in the first place. Same identifier used
        // in `willRestoreState` isn't needed since there's only ever one
        // `CBCentralManager` for the app's lifetime.
        central = CBCentralManager(delegate: self, queue: nil, options: [
            CBCentralManagerOptionRestoreIdentifierKey: "dev.swiftmesh.ble-central"
        ])
    }

    // MARK: - Scanning

    public func startScanning() {
        guard let central, central.state == .poweredOn else { return }
        isScanning = true
        // Scanning `withServices: [MeshCoreBLE.serviceUUID]` here found
        // nothing against a real node (a Heltec T096) even though it was
        // reachable and connectable: legacy BLE advertisement packets are
        // 31 bytes, and a 128-bit service UUID alone eats 16 of them, so
        // firmware commonly leaves it out of the advertisement (only
        // exposing it from the GATT table post-connect) in favor of
        // advertising its name. Scan unfiltered instead and narrow down in
        // `didDiscover` below.
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    public func stopScanning() {
        isScanning = false
        central?.stopScan()
    }

    // MARK: - Keep-alive

    func removeLinkHandler(for id: UUID) {
        linkHandlers.removeValue(forKey: id)
    }

    func setLinkHandler(for id: UUID, _ handler: @escaping @MainActor () -> Void) {
        linkHandlers[id] = handler
        // A link restored by `willRestoreState` before this handler existed
        // (restoration fires at launch, before DeviceHub registers handlers)
        // would otherwise sit unused until some other reconnect path ran.
        if connections[id]?.isReady == true {
            handler()
        }
    }

    func finishRestoration(keeping target: UUID?) {
        restorationPolicy = .selected(target)
        for id in keepAlive where !restorationPolicy.accepts(id) {
            stopKeepingAlive(id)
        }
    }

    /// The user (or a device switch) asked for this node to be disconnected:
    /// stop auto-reconnecting and cancel any outstanding pending connect.
    func stopKeepingAlive(_ id: UUID) {
        if case let .selected(target) = restorationPolicy, target == id {
            restorationPolicy = .selected(nil)
        }
        keepAlive.remove(id)
        pendingConnects.removeValue(forKey: id)?.resume(throwing: CancellationError())
        connections.removeValue(forKey: id)?.finish()
        let known = peripherals[id] ?? central?.retrievePeripherals(withIdentifiers: [id]).first
        guard let known else { return }
        if known.state == .connected { locallyCancelled.insert(id) }
        central?.cancelPeripheralConnection(known)
    }

    private func requestPendingConnect(_ id: UUID) {
        guard let central, central.state == .poweredOn,
              let peripheral = central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        peripheral.delegate = self
        peripherals[id] = peripheral
        bleLog("queued pending reconnect for \(peripheral.name ?? id.uuidString)")
        central.connect(peripheral, options: [
            CBConnectPeripheralOptionNotifyOnConnectionKey: true,
            CBConnectPeripheralOptionNotifyOnDisconnectionKey: true,
        ])
    }

    // MARK: - Connecting

    /// Connects to a previously-discovered (or otherwise known) peripheral,
    /// discovers the MeshCore GATT service and both characteristics, and
    /// subscribes to notifications. Returns once ready to send/receive.
    func connect(to id: UUID) async throws -> PeripheralConnection {
        if let existing = connections[id], existing.isReady {
            // The link is already up (a pending reconnect finished, or a
            // superseded session still holds it). Give the caller its own
            // wrapper and retire the old one: its stream ends, its sends fail
            // fast, and its eventual `disconnect(owner:)` no longer matches the
            // registered connection, so a session that outlived its attempt
            // can neither steal incoming frames nor drop the new link.
            let fresh = existing.handOff()
            connections[id] = fresh
            return fresh
        }
        // Never run two CoreBluetooth connect flows for one peripheral at
        // once (seen live as "services discovered" firing twice within the
        // same second, producing two PeripheralConnections for one link).
        guard pendingConnects[id] == nil else {
            throw BLECentralError.connectFailed(nil)
        }
        guard let central else {
            throw BLECentralError.bluetoothUnavailable(.unknown)
        }
        guard central.state == .poweredOn else {
            throw BLECentralError.bluetoothUnavailable(central.state)
        }
        let peripheral: CBPeripheral
        if let known = peripherals[id] {
            peripheral = known
        } else if let retrieved = central.retrievePeripherals(withIdentifiers: [id]).first {
            peripheral = retrieved
        } else {
            throw MeshTransportError.deviceNotFound
        }
        peripherals[id] = peripheral
        peripheral.delegate = self
        keepAlive.insert(id)
        locallyCancelled.remove(id)

        // CoreBluetooth's own `connect(_:options:)` has no built-in
        // timeout: against a real, marginal-signal node (confirmed live —
        // a peripheral advertising around -95 dBm) this call can simply
        // never invoke either delegate callback, leaving this
        // continuation (and everything awaiting it — MeshCoreSession.start,
        // and therefore DeviceConnection's whole startSession) hung
        // forever. The reconnect backoff loop only reacts to a *settled*
        // `.failed` state, so a hang here never even reaches it. Race the
        // connect against a timeout and cancel the attempt ourselves if it
        // fires.
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, !Task.isCancelled else { return }
            if let continuation = self.pendingConnects.removeValue(forKey: id) {
                // Deliberately NOT cancelling the CoreBluetooth connect: the
                // attempt fails from the app's point of view, but leaving the
                // request outstanding lets iOS finish it later (even in the
                // background) and hand the link to `linkHandlers`.
                continuation.resume(throwing: BLECentralError.connectTimedOut)
            }
        }
        defer { timeoutTask.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            pendingConnects[id] = continuation
            // A background subscription may already be in progress.
            if connections[id] != nil { return }
            // Apple recommends both notify options for any app that needs
            // reliable connect/disconnect delivery while backgrounded —
            // reported live: this connection was dropping when the screen
            // locked. `options: nil` (the previous value) opts out of both.
            central.connect(peripheral, options: [
                CBConnectPeripheralOptionNotifyOnConnectionKey: true,
                CBConnectPeripheralOptionNotifyOnDisconnectionKey: true,
            ])
        }
    }

    /// Tears down the link to `id` — but only if `owner` is the
    /// PeripheralConnection currently registered for it (or nil, to force).
    /// A transport being retired must never take down a link that a newer
    /// transport has since taken over; that exact hand-off was what turned
    /// every reconnect into the next disconnect.
    func disconnect(_ id: UUID, owner: PeripheralConnection? = nil) {
        // An owner that isn't the registered connection (including when no
        // connection is registered at all, i.e. the link already dropped) is
        // a retiring transport: it may only end itself. It used to fall
        // through when nothing was registered and cancel `peripherals[id]`,
        // which by then was the pending background reconnect.
        if let owner, connections[id] !== owner {
            owner.finish()
            return
        }
        connections[id]?.finish()
        connections.removeValue(forKey: id)
        if let peripheral = peripherals[id] {
            if peripheral.state == .connected { locallyCancelled.insert(id) }
            central?.cancelPeripheralConnection(peripheral)
        }
    }

    fileprivate func connection(for id: UUID) -> PeripheralConnection? {
        connections[id]
    }
}

// MARK: - CBCentralManagerDelegate

extension BLECentral: CBCentralManagerDelegate {
    public nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor in
            self.bluetoothState = state
            switch state {
            case .poweredOff, .resetting, .unauthorized, .unsupported:
                // CoreBluetooth invalidates every peripheral here WITHOUT
                // calling didDisconnectPeripheral, so nothing else ends the
                // links: sessions stayed "connected" on a dead radio and any
                // write awaiting a response hung forever. Tear everything
                // down the same way a disconnect would. `keepAlive` is kept,
                // so the links come back when Bluetooth does.
                for continuation in self.pendingConnects.values {
                    continuation.resume(throwing: BLECentralError.bluetoothUnavailable(state))
                }
                self.pendingConnects.removeAll()
                for connection in self.connections.values { connection.finish() }
                self.connections.removeAll()
                self.peripherals.removeAll()
                bleLog("Bluetooth state \(state.rawValue): tore down all links")
            case .poweredOn:
                // Re-queue background reconnects for every node we were
                // keeping alive; nothing else would after a power cycle.
                for id in self.keepAlive where self.connections[id] == nil {
                    self.requestPendingConnect(id)
                }
            default:
                break
            }
        }
    }

    /// Called once, only when the restoration identifier passed to
    /// `CBCentralManager`'s initializer causes the system to hand back
    /// peripherals it kept connected (or connecting) across our process
    /// being suspended or relaunched. Without this, a restored peripheral's
    /// delegate is nil and neither `peripherals` nor `connections` knows
    /// about it — the link may still be physically up at the radio level,
    /// but nothing in this app can use it until the next full reconnect.
    public nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let restoredPeripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] else { return }
        // One Task per peripheral, each capturing only that single
        // CBPeripheral — capturing the whole (non-Sendable-element) array
        // into one Task trips Swift 6 strict concurrency's region checker,
        // even though a single CBPeripheral capture is fine (matching every
        // other delegate callback in this file, e.g. didDiscover below).
        for peripheral in restoredPeripherals {
            Task { @MainActor in
                let id = peripheral.identifier
                // A manual connect after launch already owns its peripheral.
                guard !self.keepAlive.contains(id) else { return }
                guard self.restorationPolicy.accepts(id) else {
                    self.central?.cancelPeripheralConnection(peripheral)
                    return
                }
                peripheral.delegate = self
                self.peripherals[id] = peripheral
                self.keepAlive.insert(id)
                bleLog("willRestoreState: reclaimed \(peripheral.name ?? id.uuidString), state=\(peripheral.state.rawValue)")

                // Already connected restorations get no new didConnect.
                guard peripheral.state == .connected else { return }
                guard let service = peripheral.services?.first(where: { $0.uuid == MeshCoreBLE.serviceUUID }),
                      let write = service.characteristics?.first(where: { $0.uuid == MeshCoreBLE.writeCharacteristicUUID }),
                      let notify = service.characteristics?.first(where: { $0.uuid == MeshCoreBLE.notifyCharacteristicUUID })
                else {
                    peripheral.discoverServices([MeshCoreBLE.serviceUUID])
                    return
                }
                self.subscribe(peripheral, write: write, notify: notify)
            }
        }
    }

    public nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let id = peripheral.identifier
        let advertisedName = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
        // The scan itself is unfiltered (see startScanning), so anything
        // nearby shows up here — headphones, other people's devices, etc.
        // Narrow to actual MeshCore nodes: either the advertisement does
        // carry the service UUID (some firmware/transport combos may), or
        // the advertised name follows the firmware's own "MeshCore-..."
        // convention (confirmed against a real device). Check the *actual*
        // advertised name here, before any display fallback is applied
        // below — a device with no name at all must not pass just because
        // the fallback label itself happens to start with "MeshCore".
        let advertisedServiceUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        guard advertisedServiceUUIDs.contains(MeshCoreBLE.serviceUUID) || (advertisedName?.hasPrefix("MeshCore") ?? false) else {
            return
        }
        let name = advertisedName ?? "MeshCore node"
        let rssi = RSSI.intValue
        Task { @MainActor in
            self.peripherals[id] = peripheral
            self.discovered[id] = DiscoveredBLEDevice(id: id, name: name, rssi: rssi, lastSeen: .now)
        }
    }

    public nonisolated func centralManager(
        _ central: CBCentralManager,
        didConnect peripheral: CBPeripheral
    ) {
        peripheral.discoverServices([MeshCoreBLE.serviceUUID])
    }

    public nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        let id = peripheral.identifier
        bleLog("didFailToConnect \(peripheral.name ?? id.uuidString) error=\(error.map { "\($0)" } ?? "nil")")
        Task { @MainActor in
            self.pendingConnects.removeValue(forKey: id)?.resume(throwing: BLECentralError.connectFailed(error))
            if self.keepAlive.contains(id) { self.requestPendingConnect(id) }
        }
    }

    public nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        let id = peripheral.identifier
        // The disconnect *reason* is the single most useful thing
        // CoreBluetooth tells us about link instability (timeout vs. peer-
        // terminated vs. encryption/pairing failure); never drop it.
        bleLog("didDisconnectPeripheral \(peripheral.name ?? id.uuidString) error=\(error.map { "\($0)" } ?? "nil")")
        Task { @MainActor in
            self.pendingConnects.removeValue(forKey: id)?.resume(throwing: BLECentralError.disconnectedWhileConnecting)
            self.connections[id]?.finish()
            self.connections.removeValue(forKey: id)
            // Reported live: after a background disconnect, neither the
            // automatic reconnect loop nor a manual reconnect ever
            // succeeded again — only force-quitting and relaunching the
            // app fixed it. Root cause: `connect(to:)` reused this same
            // cached CBPeripheral object indefinitely; if CoreBluetooth
            // leaves it in a bad state after a disconnect, every future
            // connect attempt against that exact object keeps failing the
            // same way, forever, since retrievePeripherals(withIdentifiers:)
            // was only ever consulted when the cache was empty. Clearing it
            // here forces the next connect attempt to fetch a fresh
            // CBPeripheral instance instead of reusing a possibly-wedged one.
            self.peripherals.removeValue(forKey: id)
            // An unexpected loss (out of range, node reset, OS teardown):
            // queue a pending reconnect so iOS can complete it in the
            // background. A disconnect we asked for is not a loss.
            if self.locallyCancelled.remove(id) == nil, self.keepAlive.contains(id) {
                self.requestPendingConnect(id)
            }
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BLECentral: CBPeripheralDelegate {
    public nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == MeshCoreBLE.serviceUUID }) else {
            failPending(for: peripheral, error: error ?? MeshTransportError.serviceNotFound)
            return
        }
        peripheral.discoverCharacteristics(
            [MeshCoreBLE.writeCharacteristicUUID, MeshCoreBLE.notifyCharacteristicUUID],
            for: service
        )
    }

    public nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard error == nil,
              let writeCharacteristic = service.characteristics?.first(where: { $0.uuid == MeshCoreBLE.writeCharacteristicUUID }),
              let notifyCharacteristic = service.characteristics?.first(where: { $0.uuid == MeshCoreBLE.notifyCharacteristicUUID })
        else {
            failPending(for: peripheral, error: error ?? MeshTransportError.characteristicNotFound)
            return
        }
        bleLog("connected; services discovered. MTU withResponse=\(peripheral.maximumWriteValueLength(for: .withResponse)) withoutResponse=\(peripheral.maximumWriteValueLength(for: .withoutResponse)) writeProps=\(writeCharacteristic.properties.rawValue) notifyProps=\(notifyCharacteristic.properties.rawValue)")

        MainActor.assumeIsolated {
            subscribe(peripheral, write: writeCharacteristic, notify: notifyCharacteristic)
        }
    }

    // Register before enabling notifications to buffer early frames, but
    // only release appStart once CoreBluetooth confirms the reply channel.
    private func subscribe(_ peripheral: CBPeripheral, write: CBCharacteristic, notify: CBCharacteristic) {
        let id = peripheral.identifier
        guard keepAlive.contains(id), peripherals[id] === peripheral, connections[id] == nil else { return }
        let link = PeripheralConnection(peripheral: peripheral, writeCharacteristic: write,
                                        notifyCharacteristic: notify,
                                        supportsWriteWithoutResponse: write.properties.contains(.writeWithoutResponse))
        connections[id] = link
        peripheral.setNotifyValue(true, for: notify)
        Task { [weak self, weak link] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, let link, self.connections[id] === link, !link.isReady else { return }
            self.subscriptionChanged(link, enabled: false, error: BLECentralError.connectTimedOut)
        }
    }

    private func subscriptionChanged(_ link: PeripheralConnection, enabled: Bool, error: Error?) {
        let id = link.peripheral.identifier
        switch link.notificationState.update(enabled: enabled, failed: error != nil) {
        case .ignore: return
        case .reject:
            let failure = error ?? MeshTransportError.notConnected
            bleLog("BLE subscription failed type=\(type(of: failure)) code=\((failure as NSError).code)")
            connections.removeValue(forKey: id)?.finish()
            pendingConnects.removeValue(forKey: id)?.resume(throwing: failure)
            central?.cancelPeripheralConnection(link.peripheral)
        case .publish:
            bleLog("BLE notifications confirmed, waitingSession=\(pendingConnects[id] != nil)")
            if let waiting = pendingConnects.removeValue(forKey: id) {
                waiting.resume(returning: link)
            } else {
                linkHandlers[id]?()
            }
        }
    }

    public nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil, characteristic.uuid == MeshCoreBLE.notifyCharacteristicUUID, let data = characteristic.value else {
            return
        }
        let id = peripheral.identifier
        // The central manager was created with `queue: nil`, so this callback
        // already runs on the main queue. Delivering synchronously keeps
        // frames in arrival order; a separate Task per frame does not
        // guarantee that.
        MainActor.assumeIsolated {
            self.connections[id]?.deliver(data)
        }
    }

    public nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            guard let link = connections[peripheral.identifier], link.peripheral === peripheral,
                  link.notifyCharacteristic === characteristic else { return }
            subscriptionChanged(link, enabled: characteristic.isNotifying, error: error)
        }
    }

    public nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error { bleLog("didWriteValueFor error=\(error)") }
        let id = peripheral.identifier
        // Synchronous, like frame delivery, so write completions and incoming
        // frames are handled in the order CoreBluetooth reported them.
        MainActor.assumeIsolated {
            self.connections[id]?.resumePendingWrite(error: error)
        }
    }

    private nonisolated func failPending(for peripheral: CBPeripheral, error: Error) {
        let id = peripheral.identifier
        Task { @MainActor in
            self.pendingConnects.removeValue(forKey: id)?.resume(throwing: error)
        }
    }
}

enum BLENotificationState {
    case waiting, ready, closed
    enum Action { case ignore, publish, reject }

    mutating func update(enabled: Bool, failed: Bool) -> Action {
        guard self != .closed else { return .ignore }
        guard enabled, !failed else {
            self = .closed
            return .reject
        }
        guard self == .waiting else { return .ignore }
        self = .ready
        return .publish
    }
}

/// A ready-to-use connection to one peripheral's MeshCore characteristics.
/// Lives on `BLECentral` (MainActor); `BLETransport` (an actor) calls into
/// it via `await MainActor.run`.
@MainActor
final class PeripheralConnection {
    let peripheral: CBPeripheral
    let writeCharacteristic: CBCharacteristic
    let notifyCharacteristic: CBCharacteristic
    let supportsWriteWithoutResponse: Bool

    // NOT cached: Apple's docs for `maximumWriteValueLength(for:)` say this
    // reflects the current negotiated ATT MTU and should be queried at the
    // time of each write, not stored — MTU negotiation can still be
    // settling right when characteristics are first discovered (where this
    // used to be captured once, as `let` properties), so a write attempted
    // soon after connecting could have been sized against a stale, smaller
    // limit than what's actually available a moment later. `setChannel`'s
    // 50-byte payload is comfortably larger than anything the read-only
    // commands (which all worked reliably) ever send, which is exactly the
    // shape of bug this would produce.
    var maxWriteLengthWithResponse: Int { peripheral.maximumWriteValueLength(for: .withResponse) }
    var maxWriteLengthWithoutResponse: Int { peripheral.maximumWriteValueLength(for: .withoutResponse) }

    private let (stream, continuation) = AsyncStream<Data>.makeStream()
    // A FIFO, not a single slot: `send(withResponse: true)` awaits, so two
    // overlapping calls (e.g. from actor reentrancy on `BLETransport`) can
    // both be in flight at once. CoreBluetooth delivers `didWriteValueFor`
    // callbacks in the order writes were issued to the same peripheral, so
    // resuming the oldest continuation first keeps each call matched to its
    // own write instead of one silently clobbering (and leaking) the other.
    private var pendingWrites: [CheckedContinuation<Void, Error>] = []
    /// Acknowledgements still owed to a previous owner's writes; see `handOff()`.
    private var acksToIgnore = 0
    fileprivate var notificationState = BLENotificationState.waiting
    var isReady: Bool { notificationState == .ready }

    init(
        peripheral: CBPeripheral,
        writeCharacteristic: CBCharacteristic,
        notifyCharacteristic: CBCharacteristic,
        supportsWriteWithoutResponse: Bool
    ) {
        self.peripheral = peripheral
        self.writeCharacteristic = writeCharacteristic
        self.notifyCharacteristic = notifyCharacteristic
        self.supportsWriteWithoutResponse = supportsWriteWithoutResponse
    }

    var receivedData: AsyncStream<Data> { stream }

    /// A new wrapper over the same link for a new owner; this one is finished.
    func handOff() -> PeripheralConnection {
        let fresh = PeripheralConnection(
            peripheral: peripheral,
            writeCharacteristic: writeCharacteristic,
            notifyCharacteristic: notifyCharacteristic,
            supportsWriteWithoutResponse: supportsWriteWithoutResponse
        )
        // Writes this wrapper still has on the wire will be acknowledged
        // through whichever connection is registered by then - the fresh one.
        // Swallow those acks there so they don't complete the new owner's
        // writes early.
        fresh.notificationState = notificationState
        fresh.acksToIgnore = pendingWrites.count
        finish()
        return fresh
    }

    func deliver(_ data: Data) {
        continuation.yield(data)
    }

    func finish() {
        notificationState = .closed
        continuation.finish()
        let stillPending = pendingWrites
        pendingWrites.removeAll()
        for pending in stillPending {
            pending.resume(throwing: MeshTransportError.notConnected)
        }
    }

    func resumePendingWrite(error: Error?) {
        if acksToIgnore > 0 {
            acksToIgnore -= 1
            return
        }
        guard !pendingWrites.isEmpty else { return }
        let oldest = pendingWrites.removeFirst()
        if let error {
            oldest.resume(throwing: MeshTransportError.sendFailed("\(error)"))
        } else {
            oldest.resume()
        }
    }

    /// Each frame must fit in one ATT write; `MeshCoreSession` is expected to
    /// respect `maxWriteLengthWithResponse`/`WithoutResponse` when sizing
    /// outbound frames. We still guard here rather than silently truncating.
    func send(_ data: Data, withResponse: Bool) async throws {
        // CoreBluetooth never calls `didWriteValueFor` for a write issued on a
        // peripheral that isn't connected, and `finish()` has already drained
        // `pendingWrites`, so a send after the link dropped would wait forever -
        // while holding the session's request serializer, which in turn blocked
        // every later request and `stop()`. Fail fast instead.
        guard isReady, peripheral.state == .connected else {
            throw MeshTransportError.notConnected
        }
        let limit = withResponse ? maxWriteLengthWithResponse : maxWriteLengthWithoutResponse
        guard data.count <= limit else {
            throw MeshTransportError.sendFailed("frame of \(data.count) bytes exceeds \(limit)-byte ATT write limit")
        }
        // CoreBluetooth silently drops a write-without-response while its
        // outgoing buffer is full (`canSendWriteWithoutResponse == false`);
        // the documented approach is to wait for
        // `peripheralIsReady(toSendWriteWithoutResponse:)`. Falling back to
        // an acknowledged write in that moment keeps the frame from being
        // lost without adding a second queue for a rare case.
        if withResponse || !peripheral.canSendWriteWithoutResponse {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                pendingWrites.append(continuation)
                peripheral.writeValue(data, for: writeCharacteristic, type: .withResponse)
            }
        } else {
            peripheral.writeValue(data, for: writeCharacteristic, type: .withoutResponse)
        }
    }
}

/// `MeshTransport` conformance over a `BLECentral`-managed peripheral. One
/// instance per connected device, so `MeshSessionManager` can hold several
/// concurrently (Must: "Multiple radios / devices").
public actor BLETransport: MeshTransport {
    private let deviceID: UUID
    private let central: BLECentral
    private var connection: PeripheralConnection?
    private var forwardTask: Task<Void, Never>?

    private let (dataStream, dataContinuation) = AsyncStream<Data>.makeStream()

    public init(deviceID: UUID, central: BLECentral) {
        self.deviceID = deviceID
        self.central = central
    }

    public var receivedData: AsyncStream<Data> { dataStream }

    public var isConnected: Bool {
        get async {
            await MainActor.run { [central, deviceID] in
                central.connection(for: deviceID)?.isReady ?? false
            }
        }
    }

    public var supportsWriteWithoutResponse: Bool {
        get async {
            await MainActor.run { [connection] in connection?.supportsWriteWithoutResponse ?? false }
        }
    }

    public func connect() async throws {
        let established = try await central.connect(to: deviceID)
        connection = established
        forwardTask = Task { [dataContinuation] in
            let incoming = await established.receivedData
            for await data in incoming {
                dataContinuation.yield(data)
            }
            dataContinuation.finish()
        }
    }

    public func disconnect() async {
        forwardTask?.cancel()
        forwardTask = nil
        // A transport that never established a link has nothing of its own to
        // tear down — and cancelling here would also cancel the pending
        // reconnect that lets iOS bring the node back in the background.
        if let connection {
            await MainActor.run { [central, deviceID] in central.disconnect(deviceID, owner: connection) }
        }
        connection = nil
        dataContinuation.finish()
    }

    public func send(_ data: Data) async throws {
        guard let connection else { throw MeshTransportError.notConnected }
        try await connection.send(data, withResponse: true)
    }

    public func sendWithoutResponse(_ data: Data) async throws {
        guard let connection else { throw MeshTransportError.notConnected }
        guard connection.supportsWriteWithoutResponse else {
            try await connection.send(data, withResponse: true)
            return
        }
        try await connection.send(data, withResponse: false)
    }
}
