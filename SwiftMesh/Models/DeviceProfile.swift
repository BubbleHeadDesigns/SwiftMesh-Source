//
//  DeviceProfile.swift
//  SwiftMesh
//
//  A remembered node the user has connected to before (Must: "Multiple node
//  profiles"). `DeviceHub` loads these at launch and offers to reconnect;
//  `DeviceConnection`/`TransportKind` stay the in-memory runtime concept,
//  this is what survives a relaunch.
//

import Foundation
import SwiftData

@Model
public final class DeviceProfile {
    @Attribute(.unique) public var id: String
    public var displayName: String
    /// "ble" or "serial".
    public var transportRawValue: String
    /// BLE peripheral UUID string, or the /dev/cu.* path for serial.
    public var transportAddress: String
    public var publicKeyHex: String?
    public var lastConnectedAt: Date
    public var autoConnectOnLaunch: Bool
    public var isFavorite: Bool

    public init(
        id: String,
        displayName: String,
        transportRawValue: String,
        transportAddress: String,
        publicKeyHex: String? = nil,
        lastConnectedAt: Date = .now,
        autoConnectOnLaunch: Bool = true,
        isFavorite: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.transportRawValue = transportRawValue
        self.transportAddress = transportAddress
        self.publicKeyHex = publicKeyHex
        self.lastConnectedAt = lastConnectedAt
        self.autoConnectOnLaunch = autoConnectOnLaunch
        self.isFavorite = isFavorite
    }
}
