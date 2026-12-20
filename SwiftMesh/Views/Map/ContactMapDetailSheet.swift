//
//  ContactMapDetailSheet.swift
//  SwiftMesh
//

import SwiftUI
import CoreLocation

struct ContactMapDetailSheet: View {
    let connection: DeviceConnection
    let contact: PersistedContact
    let ownLocation: CLLocationCoordinate2D?
    /// Set when shown as a panel beside the map (wide screens) rather than
    /// as a sheet; Close calls it instead of dismissing.
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var showingLOS = false

    private var isMacPanel: Bool {
        #if os(macOS)
        onClose != nil
        #else
        false
        #endif
    }

    private var contactCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: contact.latitude, longitude: contact.longitude)
    }

    var body: some View {
        NavigationStack {
            Form {
                // The Mac panel shows the name in its own header instead.
                Section(isMacPanel ? "" : contact.advertisedName) {
                    LabeledContent("Latitude", value: String(format: "%.5f", contact.latitude))
                    LabeledContent("Longitude", value: String(format: "%.5f", contact.longitude))
                    if let mgrs = MGRSFormatter.coordinateString(for: contactCoordinate) {
                        LabeledContent("MGRS", value: mgrs)
                            .textSelection(.enabled)
                    }
                    if let ownLocation {
                        LabeledContent("Distance", value: GeoMath.formattedDistance(GeoMath.distanceMeters(ownLocation, contactCoordinate)))
                        LabeledContent("Bearing", value: GeoMath.formattedBearing(GeoMath.bearingDegrees(ownLocation, contactCoordinate)))
                    } else {
                        Text("Enable location sharing to see distance and bearing.").foregroundStyle(.secondary).font(.caption)
                    }
                }
                Section {
                    NavigationLink {
                        NodeCompassView(nodeName: contact.advertisedName, nodeCoordinate: contactCoordinate)
                    } label: {
                        Label("Point the Way", systemImage: "location.north.circle")
                    }
                    Button("Analyze Line of Sight…") { showingLOS = true }
                        .disabled(ownLocation == nil)
                }
            }
            .formStyle(.grouped)
            #if os(macOS)
            // As a panel over the map, Close lives in the panel's own header:
            // a toolbar item here was hoisted into the window's toolbar, far
            // from the panel it closes.
            .safeAreaInset(edge: .top, spacing: 0) {
                if let onClose {
                    HStack {
                        Text(contact.advertisedName)
                            .font(.headline)
                            .lineLimit(1)
                        Spacer()
                        Button("Close", systemImage: "xmark.circle.fill", action: onClose)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .keyboardShortcut(.cancelAction)
                            .help("Close")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.bar)
                }
            }
            .toolbar {
                if onClose == nil {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                }
            }
            #else
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { if let onClose { onClose() } else { dismiss() } } } }
            #endif
            .sheet(isPresented: $showingLOS) {
                if let ownLocation {
                    LineOfSightView(from: ownLocation, to: contactCoordinate, contactName: contact.advertisedName)
                }
            }
        }
        .presentationDetents([.medium])
        #if os(macOS)
        // presentationDetents is iOS-only; on macOS a Form-rooted sheet
        // with no explicit size can render with ~zero height instead of
        // sizing itself sensibly (see DeviceScannerView), so give it one.
        // Only as a sheet: the side panel is 340 pt wide, and a 420 pt
        // minimum overflowed it and clipped both edges of every row.
        .frame(minWidth: onClose == nil ? 420 : nil, minHeight: onClose == nil ? 420 : nil)
        #endif
    }
}
