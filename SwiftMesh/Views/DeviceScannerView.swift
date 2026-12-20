//
//  DeviceScannerView.swift
//  SwiftMesh
//
//  Bluetooth scan list plus, on macOS, a USB-serial port picker.
//
//  Sorted by name, not live RSSI: `BLECentral` scans with
//  `CBCentralManagerScanOptionAllowDuplicatesKey: true`, so with more than
//  one device nearby, RSSI (and therefore a signal-strength sort) can
//  change several times a second — reordering the list out from under a
//  finger trying to tap it. Name is a stable sort key; RSSI still shows
//  live per-row.
//

import SwiftUI
import CoreBluetooth

struct DeviceScannerView: View {
    // Not @Environment(DeviceHub.self) — this view is presented via the same
    // ConnectionStatusBar menu sheet path confirmed live to fatal-error on
    // that lookup for AppSettingsView (see DeviceHub.shared's doc comment).
    private var hub: DeviceHub { DeviceHub.shared! }
    @Environment(\.dismiss) private var dismiss
    /// Called with the connection the person picked, so the app can switch
    /// to it instead of staying on whichever device was selected before.
    var onSelect: (DeviceConnection) -> Void = { _ in }

    var body: some View {
        NavigationStack {
            List {
                Section("Bluetooth") {
                    switch hub.bleCentral.bluetoothState {
                    case .poweredOn:
                        if hub.bleCentral.discovered.isEmpty {
                            Text("Scanning…")
                                .foregroundStyle(.secondary)
                        }
                        // Two-level sort: names first, then identifier as a
                        // deterministic tiebreaker. Equal names previously
                        // fell back to dictionary enumeration order, which
                        // changes on every RSSI update — same-named nodes
                        // could still swap rows mid-tap.
                        ForEach(Array(hub.bleCentral.discovered.values).sorted(by: { lhs, rhs in
                            let byName = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                            if byName != .orderedSame { return byName == .orderedAscending }
                            return lhs.id.uuidString < rhs.id.uuidString
                        })) { device in
                            Button {
                                // Stop scanning explicitly right here rather
                                // than relying solely on .onDisappear below.
                                // A Mac's Bluetooth radio is shared between
                                // central-scanning and any already-connected
                                // link; leaving a scan running (even briefly,
                                // if the sheet's dismiss/onDisappear timing
                                // doesn't line up the way we'd assume) can
                                // itself destabilize a connection that's
                                // trying to establish over the same radio.
                                hub.bleCentral.stopScanning()
                                onSelect(hub.connectBLE(deviceID: device.id, name: device.name))
                                dismiss()
                            } label: {
                                HStack {
                                    Text(device.name)
                                    Spacer()
                                    Text("\(device.rssi) dBm")
                                        .foregroundStyle(.secondary)
                                        .font(.caption)
                                }
                            }
                        }
                    case .unauthorized:
                        Text("Bluetooth access is not authorized. Enable it in Settings.")
                            .foregroundStyle(.secondary)
                    case .poweredOff:
                        Text("Bluetooth is off.")
                            .foregroundStyle(.secondary)
                    default:
                        Text("Waiting for Bluetooth…")
                            .foregroundStyle(.secondary)
                    }
                }

                #if os(macOS)
                Section("USB serial") {
                    let ports = SerialPortLister.availablePorts()
                    if ports.isEmpty {
                        Text("No serial devices found.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(ports) { port in
                        Button(port.name) {
                            hub.bleCentral.stopScanning()
                            onSelect(hub.connectSerial(path: port.path))
                            dismiss()
                        }
                    }
                }
                #endif
            }
            .navigationTitle("Add device")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task {
                hub.bleCentral.startScanning()
            }
            .onDisappear {
                hub.bleCentral.stopScanning()
            }
        }
        #if os(macOS)
        // Without an explicit size, this sheet's ideal-size inference
        // collapses to near-zero height on macOS (confirmed live: the List
        // renders but its content is 1pt tall, so "Bluetooth"/"USB serial"
        // sections and their rows are all present in the view hierarchy but
        // invisible) — give it a real size instead of guessing at why
        // NavigationStack{List{...}} won't size itself in a sheet here.
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }
}
