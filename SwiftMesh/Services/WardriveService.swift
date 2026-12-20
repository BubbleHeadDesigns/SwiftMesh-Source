//
//  WardriveService.swift
//  SwiftMesh
//
//  Wardriving: while you move, repeat a zero-hop node discovery every so
//  many metres and record which repeaters and room servers answered, how
//  well each side heard the other, and where you were. With the `location`
//  background mode it keeps going with the screen off. Samples are kept per
//  device in a JSON file so a drive survives app restarts, can be reviewed
//  on a map, and can be exported (see WardriveExport).
//

import Foundation
import CoreLocation
import Security
import MeshCore
import Observation

/// One wardrive observation: a node that answered a discovery at a place,
/// or (when nothing answered) a "drop" at that place.
struct WardriveSample: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    let timestamp: Date
    let latitude: Double
    let longitude: Double
    let horizontalAccuracy: Double
    /// Full public key (hex) of the node that answered; nil for a drop.
    let nodeKeyHex: String?
    /// MeshCore node type of the responder (2 repeater, 3 room server).
    let nodeType: UInt8?
    /// How well we heard the node.
    let localSNR: Double?
    let localRSSI: Int?
    /// How well the node heard us.
    let remoteSNR: Double?
    /// The companion's noise floor at the time, dBm.
    let noiseFloor: Int?

    var isDrop: Bool { nodeKeyHex == nil }
}

/// Per-device JSON file of wardrive samples in Application Support.
struct WardriveStore {
    let deviceProfileID: String

    private var fileURL: URL? {
        guard let directory = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ) else { return nil }
        let safeID = deviceProfileID.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return directory.appendingPathComponent("wardrive-\(safeID).json")
    }

    func load() -> [WardriveSample] {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([WardriveSample].self, from: data)) ?? []
    }

    func save(_ samples: [WardriveSample]) {
        guard let fileURL, let data = try? JSONEncoder().encode(samples) else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

@MainActor
@Observable
final class WardriveService {
    /// Scan again once you've moved this far from the last scan.
    static let scanDistanceMeters: Double = 250
    /// …but never more often than this.
    static let minimumScanInterval: TimeInterval = 30
    /// MeshMapper rejects inaccurate or stale positions; so do we.
    static let maximumAccuracyMeters: Double = 50
    static let maximumFixAge: TimeInterval = 30

    private(set) var isRunning = false
    private(set) var samples: [WardriveSample] = []
    private(set) var scanCount = 0
    private(set) var status: String?

    private let diagnostics: DiagnosticsService
    private weak var connection: DeviceConnection?
    private var store: WardriveStore?
    private var loopTask: Task<Void, Never>?
    private var lastScanLocation: CLLocationCoordinate2D?
    private var lastScanAt: Date?
    private var location: LocationManager { LocationManager.shared }
    private static let locationReason = "wardrive"

    init(diagnostics: DiagnosticsService) {
        self.diagnostics = diagnostics
        Self.removeRetiredUploadSettings()
    }

    /// Wardriving used to upload to a user-set endpoint; nothing reads
    /// those settings any more, so don't leave the API key in the Keychain.
    private static func removeRetiredUploadSettings() {
        let defaults = UserDefaults.standard
        for key in ["wardriveUploadEndpoint", "wardriveAutoUpload", "wardriveExternalAntenna", "wardriveShareContact", "wardriveIATA"] {
            defaults.removeObject(forKey: key)
        }
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.swiftmesh.wardrive-upload",
        ] as CFDictionary)
    }

    func attach(connection: DeviceConnection) {
        self.connection = connection
        let store = WardriveStore(deviceProfileID: connection.profileID)
        self.store = store
        samples = store.load()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        status = String(localized: "Waiting for a precise location…")
        location.requestAuthorization()
        location.setWardriveMode(true)
        location.startUpdating(reason: Self.locationReason)
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.scanIfDue()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
        isRunning = false
        status = nil
        location.stopUpdating(reason: Self.locationReason)
        location.setWardriveMode(false)
    }

    func clearAll() {
        samples = []
        scanCount = 0
        store?.save(samples)
    }

    private func scanIfDue() async {
        guard let here = location.currentLocation,
              let accuracy = location.currentHorizontalAccuracy, accuracy >= 0,
              let fixTime = location.currentFixTimestamp else {
            status = String(localized: "Waiting for a precise location…")
            return
        }
        guard accuracy <= Self.maximumAccuracyMeters, Date().timeIntervalSince(fixTime) <= Self.maximumFixAge else {
            status = String(localized: "Location not precise enough yet (±\(Int(accuracy)) m)")
            return
        }
        guard connection?.currentSession != nil, case .connected = connection?.state else {
            status = String(localized: "Waiting for the radio to connect…")
            return
        }
        if let lastAt = lastScanAt, Date().timeIntervalSince(lastAt) < Self.minimumScanInterval { return }
        if let lastPlace = lastScanLocation, GeoMath.distanceMeters(lastPlace, here) < Self.scanDistanceMeters {
            status = String(localized: "Move \(Int(Self.scanDistanceMeters)) m for the next scan")
            return
        }

        status = String(localized: "Scanning…")
        lastScanAt = .now
        lastScanLocation = here
        await diagnostics.refreshStats()
        let noiseFloor = diagnostics.radioStats.map { Int($0.noiseFloor) }
        await diagnostics.discoverNodes()
        scanCount += 1

        let responders = diagnostics.discoveredNodes.filter {
            $0.nodeType == ContactType.repeater.rawValue || $0.nodeType == ContactType.room.rawValue
        }
        let newSamples: [WardriveSample]
        if responders.isEmpty {
            newSamples = [WardriveSample(
                timestamp: .now, latitude: here.latitude, longitude: here.longitude, horizontalAccuracy: accuracy,
                nodeKeyHex: nil, nodeType: nil, localSNR: nil, localRSSI: nil, remoteSNR: nil, noiseFloor: noiseFloor
            )]
        } else {
            newSamples = responders.map { response in
                WardriveSample(
                    timestamp: .now, latitude: here.latitude, longitude: here.longitude, horizontalAccuracy: accuracy,
                    nodeKeyHex: response.publicKey.hexString, nodeType: response.nodeType,
                    localSNR: response.snr, localRSSI: response.rssi, remoteSNR: response.snrIn, noiseFloor: noiseFloor
                )
            }
        }
        samples.append(contentsOf: newSamples)
        store?.save(samples)
        status = responders.isEmpty
            ? String(localized: "Last scan: no repeaters answered")
            : String(localized: "Last scan: \(responders.count) answered")
    }
}
