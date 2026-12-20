//
//  NeighbourSNRMapView.swift
//  SwiftMesh
//
//  A repeater's neighbour table on a map: a line from the repeater to each
//  neighbour it hears, colored by the SNR the repeater reported. Only
//  neighbours whose key prefix matches a contact with a known position can
//  be placed; the rest are listed underneath. This is what the repeater
//  says it hears, not a measured link in both directions.
//

import SwiftUI
import SwiftData
import MapKit
import MeshCore

struct NeighbourSNRMapView: View {
    let repeater: PersistedContact
    let neighbours: [Neighbour]
    @Query private var contacts: [PersistedContact]

    init(repeater: PersistedContact, neighbours: [Neighbour]) {
        self.repeater = repeater
        self.neighbours = neighbours
        let profileID = repeater.deviceProfileID
        _contacts = Query(filter: #Predicate<PersistedContact> { $0.deviceProfileID == profileID })
    }

    private struct Placed: Identifiable {
        let id: String
        let name: String
        let coordinate: CLLocationCoordinate2D
        let snr: Double
    }

    private var resolved: (placed: [Placed], unplaced: [(name: String, snr: Double)]) {
        var placed: [Placed] = []
        var unplaced: [(String, Double)] = []
        for neighbour in neighbours {
            let prefix = neighbour.publicKeyPrefix.hexString.lowercased()
            let match = contacts.first { $0.publicKeyHex.lowercased().hasPrefix(prefix) }
            if let match, match.hasLocation {
                placed.append(Placed(id: prefix, name: match.advertisedName,
                                     coordinate: CLLocationCoordinate2D(latitude: match.latitude, longitude: match.longitude),
                                     snr: neighbour.snr))
            } else {
                unplaced.append((match?.advertisedName ?? prefix, neighbour.snr))
            }
        }
        return (placed, unplaced)
    }

    var body: some View {
        let resolved = resolved
        let origin = CLLocationCoordinate2D(latitude: repeater.latitude, longitude: repeater.longitude)
        VStack(spacing: 0) {
            if repeater.hasLocation {
                Map {
                    Marker(repeater.advertisedName, systemImage: "antenna.radiowaves.left.and.right", coordinate: origin)
                        .tint(.orange)
                    ForEach(resolved.placed) { neighbour in
                        MapPolyline(coordinates: [origin, neighbour.coordinate])
                            .stroke(Self.color(forSNR: neighbour.snr), lineWidth: 3)
                        Marker("\(neighbour.name) · \(neighbour.snr, specifier: "%.1f") dB", coordinate: neighbour.coordinate)
                            .tint(Self.color(forSNR: neighbour.snr))
                    }
                }
                .frame(minHeight: 320)
            } else {
                ContentUnavailableView("No position for \(repeater.advertisedName)", systemImage: "mappin.slash",
                                       description: Text("This repeater hasn't advertised a location, so its links can't be drawn."))
                    .frame(minHeight: 200)
            }
            List {
                Section("Legend") {
                    HStack(spacing: 14) {
                        legend("≥ 5 dB", .green)
                        legend("0–5 dB", .yellow)
                        legend("< 0 dB", .red)
                    }
                    .font(.caption)
                }
                if !resolved.unplaced.isEmpty {
                    Section("No Known Position") {
                        ForEach(Array(resolved.unplaced.enumerated()), id: \.offset) { _, item in
                            LabeledContent(item.name, value: "SNR \(item.snr.formatted(.number.precision(.fractionLength(1)))) dB")
                        }
                    }
                }
            }
        }
        .navigationTitle("Neighbours SNR")
    }

    private func legend(_ label: LocalizedStringKey, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(color).frame(width: 18, height: 4).accessibilityHidden(true)
            Text(label)
        }
    }

    /// LoRa decodes well below 0 dB SNR, so "red" here is marginal, not dead.
    static func color(forSNR snr: Double) -> Color {
        switch snr {
        case 5...: .green
        case 0..<5: .yellow
        default: .red
        }
    }
}
