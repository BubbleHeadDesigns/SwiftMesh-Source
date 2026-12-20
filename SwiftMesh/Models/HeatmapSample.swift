//
//  HeatmapSample.swift
//  SwiftMesh
//
//  Opt-in, local-only phone location paired with the SNR/RSSI of a mesh
//  packet the radio physically heard at that moment (any RX-log entry that
//  reports a signal reading, not just messages addressed to this node) —
//  the raw data for a real coverage heatmap, as opposed to MapTabView's
//  per-contact best-SNR marker approximation. Never sent to the mesh.
//

import Foundation
import SwiftData

@Model
public final class HeatmapSample {
    @Attribute(.unique) public var id: UUID
    public var deviceProfileID: String
    public var latitude: Double
    public var longitude: Double
    public var snr: Double
    public var rssi: Int?
    public var recordedAt: Date

    public init(
        id: UUID = UUID(), deviceProfileID: String, latitude: Double, longitude: Double,
        snr: Double, rssi: Int? = nil, recordedAt: Date = .now
    ) {
        self.id = id
        self.deviceProfileID = deviceProfileID
        self.latitude = latitude
        self.longitude = longitude
        self.snr = snr
        self.rssi = rssi
        self.recordedAt = recordedAt
    }
}
