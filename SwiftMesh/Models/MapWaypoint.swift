//
//  MapWaypoint.swift
//  SwiftMesh
//
//  Local planning points imported from GPX or created in the app. These are
//  deliberately distinct from radio contacts and never synchronize to the
//  companion node.
//

import Foundation
import SwiftData

@Model
public final class MapWaypoint {
    @Attribute(.unique) public var id: UUID
    public var deviceProfileID: String
    public var name: String
    public var waypointType: String
    public var latitude: Double
    public var longitude: Double
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        deviceProfileID: String,
        name: String,
        waypointType: String = "Waypoint",
        latitude: Double,
        longitude: Double,
        createdAt: Date = .now
    ) {
        self.id = id
        self.deviceProfileID = deviceProfileID
        self.name = name
        self.waypointType = waypointType
        self.latitude = latitude
        self.longitude = longitude
        self.createdAt = createdAt
    }
}

extension MapWaypoint: Hashable {
    public static func == (lhs: MapWaypoint, rhs: MapWaypoint) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
