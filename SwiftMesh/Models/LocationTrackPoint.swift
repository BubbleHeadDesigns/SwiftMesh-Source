//
//  LocationTrackPoint.swift
//  SwiftMesh
//
//  Opt-in, local-only phone location history for user-recorded map tracks.
//  This data is never inferred from mesh packets or sent to the companion.
//

import Foundation
import SwiftData

@Model
public final class LocationTrackPoint {
    @Attribute(.unique) public var id: UUID
    public var deviceProfileID: String
    public var latitude: Double
    public var longitude: Double
    public var recordedAt: Date

    public init(id: UUID = UUID(), deviceProfileID: String, latitude: Double, longitude: Double, recordedAt: Date = .now) {
        self.id = id
        self.deviceProfileID = deviceProfileID
        self.latitude = latitude
        self.longitude = longitude
        self.recordedAt = recordedAt
    }
}
