//
//  AddCustomTileSourceView.swift
//  SwiftMesh
//
//  Map Options > Basemap > Add Custom Tile Source… — lets the user point
//  the map at any validated HTTPS XYZ tile service (OpenTopoMap, a self-
//  hosted tile server, etc.), matching mesh-client's custom map sources
//  feature. Also doubles as the management surface for sources already
//  added, since the list is short enough not to need its own screen.
//

import SwiftUI

struct AddCustomTileSourceView: View {
    @Environment(\.dismiss) private var dismiss
    /// Called once per dismissal: with a freshly added source if "Add" was
    /// tapped and it validated, or `nil` if the sheet was just dismissed
    /// after editing/removing existing sources without adding a new one.
    let onFinished: (CustomTileSource?) -> Void

    @State private var name = ""
    @State private var urlTemplate = ""
    @State private var validationError: String?
    private var store: CustomTileSourceStore { CustomTileSourceStore.shared }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    TextField("https://example.com/{z}/{x}/{y}.png", text: $urlTemplate)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .autocorrectionDisabled()
                    if let validationError {
                        Text(validationError).font(.caption).foregroundStyle(.red)
                    }
                    Button("Add") {
                        add()
                    }
                } header: {
                    Text("Add Custom Tile Source")
                } footer: {
                    Text("Must be HTTPS and contain {z}, {x}, and {y} placeholders. Only public, validated sources — this fetches tiles directly from whatever URL you enter.")
                }
                if !store.sources.isEmpty {
                    Section("Your Custom Sources") {
                        ForEach(store.sources) { source in
                            VStack(alignment: .leading) {
                                Text(source.name)
                                Text(source.urlTemplate).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .onDelete { store.remove(at: $0) }
                    }
                }
            }
            .navigationTitle("Custom Tile Sources")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        onFinished(nil)
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 420)
        #endif
    }

    private func add() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if let error = store.add(name: trimmedName, urlTemplate: trimmedURL) {
            validationError = error.errorDescription
            return
        }
        validationError = nil
        let added = CustomTileSource(name: trimmedName, urlTemplate: trimmedURL)
        name = ""
        urlTemplate = ""
        onFinished(added)
        dismiss()
    }
}
