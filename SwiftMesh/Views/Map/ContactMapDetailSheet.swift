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

    private var contactCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: contact.latitude, longitude: contact.longitude)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(contact.advertisedName) {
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
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { if let onClose { onClose() } else { dismiss() } } } }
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
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }
}
