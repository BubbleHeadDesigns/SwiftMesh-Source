#if DEBUG
import SwiftUI
import MeshCore

struct SimulatedMeshView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var mesh = SimulatedMesh()

    private var sitePicker: some View {
        Picker("Operator", selection: $mesh.site) {
            ForEach(SimulatedMesh.Site.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
    }

    var body: some View {
        Form {
            Section {
                Label("Simulation only · no radio traffic or real locations", systemImage: "testtube.2")
                    .font(.callout)
                if typeSize.isAccessibilitySize {
                    sitePicker.pickerStyle(.inline)
                } else {
                    sitePicker.pickerStyle(.segmented)
                }
                if let suggestion = mesh.recommendation {
                    RouteRecommendationSummary(suggestion: suggestion)
                }
                Button("Find Best Route") {
                    mesh.selection = mesh.best?.id
                    mesh.result = "Selected the highest ranked compatible route."
                }
            }
            Section("Demo Ridge · paths") {
                ForEach(mesh.history.routes) { row in
                    Button {
                        mesh.selection = row.id
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(row.path.hops.isEmpty ? "Direct" : row.path.hops.joined(separator: " → "))
                                Text("\(mesh.savedSite(for: row).rawValue) · Replies \(row.successes) · Timeouts \(row.failures)")
                                    .font(.caption)
                                    .foregroundStyle(Color.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if let score = row.score(from: mesh.site.point, now: .now) {
                                Text("\(Int(score * 100))/100")
                            } else { Text("Expired") }
                            if mesh.selection == row.id { Image(systemName: "checkmark").accessibilityLabel("Selected") }
                        }
                    }
                }
            }
            if let row = mesh.selected {
                Section("Simulated restore") {
                    RouteDiagram(route: row, contact: mesh.destination, index: mesh.index)
                    LabeledContent("Active", value: mesh.activeLabel)
                    if let active = mesh.activePath, active != row.path {
                        Text("Replies and timeouts use the active path. Restore the selected path to test it.")
                            .font(.callout)
                    }
                    Toggle("Ignore simulated write", isOn: $mesh.mismatch)
                    Button("Restore Selected Path") { Task { await mesh.restore() } }
                        .disabled(row.score(from: nil, now: .now) == nil)
                    Button("Simulate Reply") { mesh.test(success: true) }.disabled(mesh.active.isFloodPath)
                    Button("Simulate Timeout") { mesh.test(success: false) }.disabled(mesh.active.isFloodPath)
                    Text(mesh.result).font(.callout)
                }
            }
            Button("Reset Simulation") { mesh = SimulatedMesh() }
        }
        .formStyle(.grouped)
        .navigationTitle("Simulated Mesh")
        #if os(iOS)
        .navigationBarTitleDisplayMode(typeSize.isAccessibilitySize ? .inline : .automatic)
        #elseif os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }
}
#endif
