//
//  LineOfSightView.swift
//  SwiftMesh
//

import SwiftUI
import CoreLocation
import Charts

struct LineOfSightView: View {
    let from: CLLocationCoordinate2D
    let to: CLLocationCoordinate2D
    let contactName: String
    @Environment(\.dismiss) private var dismiss

    @State private var frequencyMHz: Double = 915
    @State private var txHeight: Double = 2
    @State private var rxHeight: Double = 2
    @State private var result: LineOfSightResult?
    @State private var isLoading = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Link Parameters") {
                    LabeledContent("Distance", value: GeoMath.formattedDistance(GeoMath.distanceMeters(from, to)))
                    HStack { Text("Frequency (MHz)"); Spacer(); TextField("", value: $frequencyMHz, format: .number).multilineTextAlignment(.trailing).frame(width: 80) }
                    HStack { Text("My antenna height (m)"); Spacer(); TextField("", value: $txHeight, format: .number).multilineTextAlignment(.trailing).frame(width: 80) }
                    HStack { Text("\(contactName) antenna height (m)"); Spacer(); TextField("", value: $rxHeight, format: .number).multilineTextAlignment(.trailing).frame(width: 80) }
                    Button(isLoading ? "Analyzing…" : "Analyze") { Task { await analyze() } }
                        .disabled(isLoading)
                }

                if let result {
                    Section(result.isClear ? "Clear line of sight" : "Obstructed") {
                        Chart(result.samples) { sample in
                            LineMark(x: .value("Distance", sample.distanceMeters), y: .value("Ground", sample.groundElevationMeters))
                                .foregroundStyle(.brown)
                            LineMark(x: .value("Distance", sample.distanceMeters), y: .value("Line of sight", sample.lineOfSightHeightMeters))
                                .foregroundStyle(.blue)
                        }
                        .frame(height: 180)
                        LabeledContent("Worst-case clearance", value: String(format: "%.1f m", result.worstClearanceMeters))
                    }
                }
                if let errorText {
                    Text(errorText).foregroundStyle(Color.accessibleError)
                }
                Text("Elevation data from Open-Meteo; assumes a 4/3-effective-Earth-radius model and 60% first-Fresnel-zone clearance. Not a substitute for an on-site survey.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .navigationTitle("Line of Sight")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        #if os(macOS)
        // See DeviceScannerView: a List/Form-rooted sheet with no explicit
        // size can render with ~zero height on macOS instead of sizing
        // itself sensibly. Applying the same defensive fix here.
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    private func analyze() async {
        isLoading = true
        errorText = nil
        do {
            result = try await LineOfSightCalculator.analyze(
                from: from, to: to, frequencyMHz: frequencyMHz, txHeightM: txHeight, rxHeightM: rxHeight
            )
        } catch {
            errorText = "Could not fetch elevation data: \(error.userMessage)"
        }
        isLoading = false
    }
}
