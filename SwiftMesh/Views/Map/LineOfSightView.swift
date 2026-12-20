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
    @State private var terrain: TerrainProfile?
    @State private var result: LineOfSightResult?
    @State private var isLoading = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Distance", value: GeoMath.formattedDistance(GeoMath.distanceMeters(from, to)))
                    HStack { Text("Frequency (MHz)"); Spacer(); TextField("", value: $frequencyMHz, format: .number).multilineTextAlignment(.trailing).frame(width: 80) }
                    HStack { Text("My antenna height (m)"); Spacer(); TextField("", value: $txHeight, format: .number).multilineTextAlignment(.trailing).frame(width: 80) }
                    HStack { Text("\(contactName) antenna height (m)"); Spacer(); TextField("", value: $rxHeight, format: .number).multilineTextAlignment(.trailing).frame(width: 80) }
                    if let terrain, terrain.matches(from, to) {
                        LabeledContent("Open-Meteo terrain", value: terrain.fetchedAt.formatted())
                        LabeledContent("Elevation samples", value: String(terrain.elevations.count))
                        Button("Recalculate Offline") {
                            result = try? LineOfSightCalculator.recalculate(terrain, frequencyMHz: frequencyMHz,
                                                                          txHeightM: txHeight, rxHeightM: rxHeight)
                            errorText = result == nil ? String(localized: "Check the frequency and antenna heights.") : nil
                        }
                        Text("Uses the terrain from this sheet until you close it. Offline map tiles contain no elevation profile.")
                            .font(.caption)
                    }
                    Button(isLoading ? "Analyzing…" : "Analyze Online") { Task { await analyze() } }
                        .disabled(isLoading)
                } header: {
                    Text("Link Parameters")
                } footer: {
                    // Shown before the request: `from` is the phone's own
                    // position, sent to Open-Meteo at full precision, and
                    // Open-Meteo keeps request logs for up to 90 days
                    // (open-meteo.com/en/terms). The host manifest declares
                    // precise location for app functionality.
                    Text("Analyze Online sends your location and \(contactName)'s location to Open-Meteo (open-meteo.com) to look up terrain heights. Open-Meteo keeps server logs for up to 90 days.")
                }

                .disabled(isLoading)
                .onChange(of: [frequencyMHz, txHeight, rxHeight, from.latitude, from.longitude, to.latitude, to.longitude]) {
                    result = nil
                    errorText = nil
                }

                if let result, result.terrain.matches(from, to) {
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
        guard !isLoading else { return }
        isLoading = true
        result = nil
        errorText = nil
        do {
            result = try await LineOfSightCalculator.analyze(
                from: from, to: to, frequencyMHz: frequencyMHz, txHeightM: txHeight, rxHeightM: rxHeight
            )
            terrain = result?.terrain
        } catch LineOfSightError.invalidParameters {
            errorText = String(localized: "Check the frequency and antenna heights.")
        } catch {
            errorText = "Could not fetch elevation data: \(error.userMessage)"
        }
        isLoading = false
    }
}
