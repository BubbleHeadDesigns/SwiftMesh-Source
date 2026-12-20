//
//  NodesView.swift
//  SwiftMeshWatch
//
//  Recently heard nodes, favourites first, then nearest. Tapping one opens
//  the compass pointing at it.
//

import SwiftUI
import CoreLocation

struct NodesView: View {
    @Environment(WatchConnectivityClient.self) private var client
    @Environment(WatchLocation.self) private var location
    @State private var list: WatchNodeList?
    @State private var isLoading = true

    /// The watch's own fix, or the radio's advertised position as a fallback.
    private var origin: CLLocationCoordinate2D? {
        if let coordinate = location.coordinate { return coordinate }
        guard let lat = list?.ownLatitude, let lon = list?.ownLongitude else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    private func distance(to node: WatchNode) -> Double? {
        guard let origin, let lat = node.latitude, let lon = node.longitude else { return nil }
        return GeoMath.distanceMeters(origin, CLLocationCoordinate2D(latitude: lat, longitude: lon))
    }

    private var sortedNodes: [WatchNode] {
        (list?.nodes ?? []).sorted { a, b in
            if a.isFavorite != b.isFavorite { return a.isFavorite }
            switch (distance(to: a), distance(to: b)) {
            case let (da?, db?): return da < db
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.lastHeard > b.lastHeard
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if list == nil {
                    ContentUnavailableView(
                        "iPhone Not Reachable",
                        systemImage: "iphone.slash",
                        description: Text("Bring your iPhone nearby to load nodes.")
                    )
                } else if sortedNodes.isEmpty {
                    Text("No nodes heard yet").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(sortedNodes) { node in
                    NavigationLink(value: node) {
                        NodeRow(node: node, distance: distance(to: node))
                    }
                }
            }
            .navigationTitle("Nodes")
            .navigationDestination(for: WatchNode.self) { node in
                NodeCompassView(node: node, fallbackOrigin: origin)
            }
            .navigationDestination(for: WatchChatSummary.self) { chat in
                ChatThreadView(chat: chat)
            }
        }
        .task { await load() }
        .onAppear { location.start() }
        .onDisappear { location.stop() }
    }

    private func load() async {
        if let fetched = await client.fetchNodes() { list = fetched }
        isLoading = false
    }
}

private struct NodeRow: View {
    let node: WatchNode
    let distance: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: node.kind.symbolName).foregroundStyle(.secondary)
                Text(node.name).font(.headline).lineLimit(1)
                if node.isFavorite {
                    Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                        .accessibilityLabel("Favourite")
                }
            }
            HStack(spacing: 6) {
                if let distance {
                    Text(GeoMath.formattedDistance(distance))
                } else if !node.hasPosition {
                    Text("No position")
                }
                Text(node.lastHeard, style: .relative)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }
}

extension WatchNode.Kind {
    var symbolName: String {
        switch self {
        case .chat: "person.fill"
        case .repeater: "antenna.radiowaves.left.and.right"
        case .room: "person.3.fill"
        case .sensor: "sensor.fill"
        }
    }
}
