//
//  OfflineRegionDownloadView.swift
//  SwiftMesh
//
//  The "Download Area for Offline Use" sheet: pick a tile source and zoom
//  range for the area currently on screen, see how many tiles that is and
//  roughly how big, then download it as an offline pack. See
//  OfflineRegionDownloader for which sources are offered and why.
//

import SwiftUI
import MapKit

struct OfflineRegionDownloadView: View {
    let region: MKCoordinateRegion
    let sources: [OfflineTileSource]
    let directory: URL
    let onFinished: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var downloader = OfflineRegionDownloader()
    @State private var sourceID: String
    @State private var minZoom: Int
    @State private var maxZoom: Int
    @State private var name = String(localized: "Offline Area \(Date.now.formatted(date: .abbreviated, time: .omitted))")
    @State private var downloadTask: Task<Void, Never>?
    @State private var failureMessage: String?

    init(region: MKCoordinateRegion, sources: [OfflineTileSource], directory: URL, onFinished: @escaping (URL) -> Void) {
        self.region = region
        self.sources = sources
        self.directory = directory
        self.onFinished = onFinished
        _sourceID = State(initialValue: sources.first?.id ?? "")
        // Start from roughly the zoom the area is being viewed at.
        let viewZoom = Int(log2(360 / max(region.span.longitudeDelta, 0.0001))).clamped(to: 1...16)
        _minZoom = State(initialValue: max(1, viewZoom - 2))
        _maxZoom = State(initialValue: min(16, viewZoom + 3))
    }

    private var source: OfflineTileSource? { sources.first { $0.id == sourceID } }

    private var tileCount: Int {
        TileMath.ranges(for: region, zooms: minZoom...max(minZoom, maxZoom)).reduce(0) { $0 + $1.count }
    }

    private var isTooBig: Bool { tileCount > OfflineRegionDownloader.maxTiles }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Map Source", selection: $sourceID) {
                        ForEach(sources) { Text($0.name).tag($0.id) }
                    }
                    TextField("Name", text: $name)
                } footer: {
                    Text("USGS maps cover the United States only. Apple Maps and OpenStreetMap's public servers don't allow downloading areas, so they aren't offered; add a custom tile source (Map Options › Basemap) to use another provider whose terms allow it.")
                }
                Section {
                    Stepper("Closest Zoom: \(maxZoom)", value: $maxZoom, in: minZoom...18)
                    Stepper("Widest Zoom: \(minZoom)", value: $minZoom, in: 1...maxZoom)
                } header: {
                    Text("Detail")
                } footer: {
                    if isTooBig {
                        Text("That's \(tileCount) tiles — more than the \(OfflineRegionDownloader.maxTiles) limit. Zoom the map in to a smaller area, or lower the closest zoom.")
                            .foregroundStyle(Color.accessibleError)
                    } else {
                        Text("\(tileCount) tiles, about \(ByteCountFormatter.string(fromByteCount: Int64(tileCount * OfflineRegionDownloader.estimatedBytesPerTile), countStyle: .file)).")
                    }
                }
                if downloader.isRunning || downloader.completed > 0 {
                    Section("Progress") {
                        ProgressView(value: Double(downloader.completed + downloader.failed), total: Double(max(downloader.total, 1)))
                        // Ints, not pre-formatted text, so each language can plural
                        // "tiles"; Text still formats them for the locale.
                        Text("\(downloader.completed) of \(downloader.total) tiles")
                            .font(.caption.monospacedDigit())
                        if downloader.failed > 0 {
                            Text("\(downloader.failed) failed")
                                .font(.caption.monospacedDigit())
                        }
                    }
                }
                if let failureMessage {
                    Text(failureMessage).foregroundStyle(Color.accessibleError)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Download Area")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        downloadTask?.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Download") { start() }
                        .disabled(downloader.isRunning || isTooBig || source == nil || tileCount == 0)
                }
            }
            .interactiveDismissDisabled(downloader.isRunning)
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 440)
        #endif
    }

    private func start() {
        guard let source else { return }
        failureMessage = nil
        let zooms = minZoom...maxZoom
        downloadTask = Task {
            let url = await downloader.download(region: region, zooms: zooms, source: source, name: name, into: directory)
            guard !Task.isCancelled else { return }
            if let url {
                ActionToastCenter.shared.show(downloader.failed > 0
                    ? "Offline map saved; \(downloader.failed) tiles couldn't be downloaded"
                    : "Offline map saved")
                onFinished(url)
                dismiss()
            } else {
                failureMessage = String(localized: "Nothing was downloaded. Check your connection, and that this source covers the area.")
            }
        }
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
