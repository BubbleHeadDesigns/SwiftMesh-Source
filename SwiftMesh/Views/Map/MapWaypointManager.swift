//
//  MapWaypointManager.swift
//  SwiftMesh
//

import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import CoreLocation

struct MapWaypointManager: View {
    let deviceProfileID: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var waypoints: [MapWaypoint]
    @State private var name = ""
    @State private var waypointType = "Waypoint"
    @State private var latitude = ""
    @State private var longitude = ""
    @State private var showingGPXImporter = false
    @State private var importError: String?
    @State private var importSummary: String?

    init(deviceProfileID: String) {
        self.deviceProfileID = deviceProfileID
        _waypoints = Query(filter: #Predicate<MapWaypoint> { $0.deviceProfileID == deviceProfileID }, sort: \MapWaypoint.createdAt)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Add Local Waypoint") {
                    TextField("Name", text: $name)
                    TextField("Type", text: $waypointType)
                    TextField("Latitude", text: $latitude)
                    TextField("Longitude", text: $longitude)
                    Button("Add Waypoint") { addWaypoint() }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || Double(latitude) == nil || Double(longitude) == nil)
                    Text("Local waypoints and imported tracks stay in SwiftMesh. They are not sent to the companion or advertised to the mesh.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Saved Waypoints") {
                    ForEach(waypoints) { waypoint in
                        VStack(alignment: .leading) {
                            Text(waypoint.name)
                            Text(waypointDetails(waypoint))
                                .font(.caption).foregroundStyle(.secondary)
                            if let mgrs = mgrsReference(for: waypoint) {
                                Text(mgrs)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .onDelete(perform: deleteWaypoints)
                }
            }
            .navigationTitle("Local Waypoints")
            .toolbar {
                ToolbarItem(placement: .primaryAction) { Button("Import GPX") { showingGPXImporter = true } }
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .fileImporter(isPresented: $showingGPXImporter, allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml], allowsMultipleSelection: false) { result in
                importGPX(result)
            }
            .alert("GPX Import Failed", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("OK", role: .cancel) { importError = nil }
            } message: { Text(importError ?? "") }
            .alert("GPX Imported", isPresented: Binding(get: { importSummary != nil }, set: { if !$0 { importSummary = nil } })) {
                Button("OK", role: .cancel) { importSummary = nil }
            } message: { Text(importSummary ?? "") }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    private func addWaypoint() {
        guard let lat = Double(latitude), let lon = Double(longitude), (-90...90).contains(lat), (-180...180).contains(lon) else { return }
        modelContext.insert(MapWaypoint(deviceProfileID: deviceProfileID, name: name.trimmingCharacters(in: .whitespacesAndNewlines), waypointType: waypointType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Waypoint" : waypointType.trimmingCharacters(in: .whitespacesAndNewlines), latitude: lat, longitude: lon))
        try? modelContext.save()
        name = ""; waypointType = "Waypoint"; latitude = ""; longitude = ""
    }

    private func deleteWaypoints(at offsets: IndexSet) {
        for offset in offsets { modelContext.delete(waypoints[offset]) }
        try? modelContext.save()
    }

    private func waypointDetails(_ waypoint: MapWaypoint) -> String {
        let latitude = String(format: "%.5f", waypoint.latitude)
        let longitude = String(format: "%.5f", waypoint.longitude)
        return "\(waypoint.waypointType) · \(latitude), \(longitude)"
    }

    private func mgrsReference(for waypoint: MapWaypoint) -> String? {
        let coordinate = CLLocationCoordinate2D(latitude: waypoint.latitude, longitude: waypoint.longitude)
        return MGRSFormatter.coordinateString(for: coordinate)
    }

    private func importGPX(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result, let url = urls.first else {
            if case let .failure(error) = result { importError = error.localizedDescription }
            return
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let imported = try GPXWaypointParser.parseDocument(Data(contentsOf: url))
            guard !imported.waypoints.isEmpty || !imported.trackPoints.isEmpty else {
                importError = "No valid GPX waypoints or track points were found."
                return
            }
            for point in imported.waypoints {
                modelContext.insert(MapWaypoint(deviceProfileID: deviceProfileID, name: point.name, waypointType: point.type, latitude: point.latitude, longitude: point.longitude))
            }
            for point in imported.trackPoints {
                modelContext.insert(LocationTrackPoint(deviceProfileID: deviceProfileID, latitude: point.latitude, longitude: point.longitude, recordedAt: point.recordedAt ?? .now))
            }
            try modelContext.save()
            importSummary = "Imported \(imported.waypoints.count) waypoint(s) and \(imported.trackPoints.count) local track point(s)."
        } catch {
            importError = "Couldn't read that GPX file: \(error.localizedDescription)"
        }
    }
}
