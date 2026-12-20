//
//  WardriveView.swift
//  SwiftMesh
//
//  Start/stop a wardrive, watch it map which repeaters answer where, and
//  export the results as CSV, GeoJSON or KML (see WardriveExport).
//

import SwiftUI
import MapKit

struct WardriveView: View {
    let wardrive: WardriveService

    @State private var confirmingClear = false
    @State private var confirmingRestore = false

    /// Markers are capped so a long drive doesn't swamp the map.
    private static let maximumMarkers = 1500

    var body: some View {
        List {
            if let issue = wardrive.storageIssue {
                Section("Survey Storage") {
                    switch issue {
                    case .recovered:
                        Text("Showing the previous save because the latest file is unavailable. Recent scans may be missing.")
                        Button("Restore Previous Save") { confirmingRestore = true }
                            .confirmationDialog("Replace the latest file with the previous save?", isPresented: $confirmingRestore, titleVisibility: .visible) {
                                Button("Restore Previous Save", role: .destructive) { wardrive.retryStorage() }
                            }
                        Button("Retry Latest File") { wardrive.reload() }
                    case .unreadable:
                        Text("Could not read survey history. Recording is paused to protect it.")
                        Button("Retry Loading") { wardrive.reload() }
                    case .unsaved:
                        Text("Recording stopped. Export the samples or retry saving before leaving the app.")
                        Button("Retry Saving") { wardrive.retryStorage() }
                    case .clearFailed:
                        Text("Could not finish clearing survey history.")
                        Button("Reload History") { wardrive.reload() }
                    }
                }
            }
            Section {
                Button {
                    wardrive.isRunning ? wardrive.stop() : wardrive.start()
                } label: {
                    Label(
                        wardrive.isRunning ? "Stop Wardriving" : "Start Wardriving",
                        systemImage: wardrive.isRunning ? "stop.circle.fill" : "car.fill"
                    )
                }
                .disabled(wardrive.storageIssue != nil)
                if let status = wardrive.status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Scans this session", value: "\(wardrive.scanCount)")
                LabeledContent("Samples recorded", value: "\(wardrive.samples.count)")
            } footer: {
                Text("Scans for nearby repeaters every \(Int(WardriveService.scanDistanceMeters)) m while you move, including with the screen off. Keep the radio connected; each scan is a short zero-hop broadcast.")
            }

            if !wardrive.samples.isEmpty {
                NavigationLink("Compare Saved Surveys") {
                    SurveyComparison(samples: wardrive.samples)
                }
            }
            Section("Coverage") {
                coverageMap
                    .frame(height: 280)
                    .listRowInsets(EdgeInsets())
                HStack(spacing: 12) {
                    legendItem("Strong", color: .green)
                    legendItem("Workable", color: .yellow)
                    legendItem("Marginal", color: .red)
                    legendItem("No answer", color: .gray)
                }
                .font(.caption2)
            }

            Section {
                ForEach(WardriveExportFormat.allCases) { format in
                    ShareLink(
                        item: WardriveExportFile(samples: wardrive.samples, format: format),
                        preview: SharePreview("Wardrive (\(wardrive.samples.count) samples)")
                    ) {
                        Label("Export \(format.label)", systemImage: "square.and.arrow.up")
                    }
                    .disabled(wardrive.samples.isEmpty)
                }
            } header: {
                Text("Export")
            } footer: {
                Text("All samples for this radio, including precise locations and responder keys. CSV opens in spreadsheets and Google My Maps, GeoJSON in QGIS or geojson.io, and KML in Google Earth with the same colours as the map above.")
            }

            Section {
                Button("Clear All Samples", role: .destructive) { confirmingClear = true }
                    .disabled(wardrive.samples.isEmpty || wardrive.isRunning || wardrive.storageIssue == .recovered)
            }
        }
        .navigationTitle("Wardrive")
        .confirmationDialog("Delete all \(wardrive.samples.count) wardrive samples?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) { wardrive.clearAll() }
        } message: {
            Text("This also deletes the recovery copy. Export first to keep your samples.")
        }
    }

    private var coverageMap: some View {
        let shown = wardrive.samples.suffix(Self.maximumMarkers)
        return Map {
            ForEach(Array(shown)) { sample in
                Annotation("", coordinate: CLLocationCoordinate2D(latitude: sample.latitude, longitude: sample.longitude)) {
                    Circle()
                        .fill(color(for: sample))
                        .frame(width: 9, height: 9)
                        .overlay(Circle().stroke(.white, lineWidth: 1))
                }
            }
            UserAnnotation()
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .accessibilityLabel("Map of \(wardrive.samples.count) wardrive samples")
    }

    private func color(for sample: WardriveSample) -> Color {
        guard let snr = sample.localSNR, !sample.isDrop else { return .gray }
        return TraceRoute.color(forSNR: snr)
    }

    private func legendItem(_ title: LocalizedStringKey, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title)
        }
    }
}

private struct SurveyComparison: View {
    let samples: [WardriveSample]

    var body: some View {
        List {
            ForEach(WardriveSurvey.summaries(samples)) { survey in
                Section {
                    if let scans = survey.scans {
                        LabeledContent("Answered scans", value: "\(scans - survey.drops) / \(scans)")
                    }
                    LabeledContent("No answer", value: String(survey.drops))
                    LabeledContent("Distinct responders", value: String(survey.responders))
                    LabeledContent("Samples", value: String(survey.samples.count))
                    Menu("Export This Survey") {
                        ForEach(WardriveExportFormat.allCases) { format in
                            ShareLink(item: WardriveExportFile(samples: survey.samples, format: format),
                                      preview: SharePreview("Survey (\(survey.samples.count) samples)")) {
                                Text(verbatim: format.label)
                            }
                        }
                    }
                } header: {
                    if survey.id == nil { Text("Earlier samples without survey IDs") }
                    else { Text(survey.started.formatted(date: .abbreviated, time: .standard)) }
                }
            }
        }
        .navigationTitle("Compare Surveys")
    }
}
