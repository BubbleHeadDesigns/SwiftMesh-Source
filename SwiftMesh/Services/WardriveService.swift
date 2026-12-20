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

    // Optional for pre-session files. A scan may yield multiple responders.
    var surveyID: UUID?
    var scanID: UUID?

    var isDrop: Bool { nodeKeyHex == nil }
}

/// Per-device JSON file of wardrive samples in Application Support.
struct WardriveStore {
    let deviceProfileID: String

    var directory: URL? = nil

    func url() throws -> URL {
        let base = try directory ?? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let safeID = deviceProfileID.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return base.appendingPathComponent("wardrive-\(safeID).json")
    }

    private func previous(_ url: URL) -> URL { url.appendingPathExtension("previous") }

    private func read(_ url: URL) throws -> [WardriveSample] {
        let samples = try JSONDecoder().decode([WardriveSample].self, from: Data(contentsOf: url))
        guard samples.allSatisfy(\.isValidSurveyPoint) else { throw CocoaError(.fileReadCorruptFile) }
        return samples
    }

    func load() throws -> (samples: [WardriveSample], recovered: Bool) {
        let file = try url()
        do {
            return (try read(file), false)
        } catch {
            if let backup = try? read(previous(file)) { return (backup, true) }
            if (error as? CocoaError)?.code == .fileReadNoSuchFile,
               !FileManager.default.fileExists(atPath: previous(file).path) { return ([], false) }
            throw error
        }
    }

    func save(_ samples: [WardriveSample]) throws {
        guard samples.allSatisfy(\.isValidSurveyPoint) else { throw CocoaError(.fileWriteUnknown) }
        let file = try url()
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        let data = try JSONEncoder().encode(samples)
        if FileManager.default.fileExists(atPath: file.path) {
            let old = try Data(contentsOf: file)
            // Never rotate unreadable bytes over a working recovery copy.
            let valid = try JSONDecoder().decode([WardriveSample].self, from: old)
            guard valid.allSatisfy(\.isValidSurveyPoint) else { throw CocoaError(.fileReadCorruptFile) }
            try old.write(to: previous(file), options: options)
        }
        try data.write(to: file, options: options)
    }

    func restorePrevious() throws -> [WardriveSample] {
        let file = try url()
        let saved = try read(previous(file))
        try JSONEncoder().encode(saved).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return saved
    }

    func clear() throws {
        let file = try url()
        if FileManager.default.fileExists(atPath: previous(file).path) {
            try FileManager.default.removeItem(at: previous(file))
        }
        try Data("[]".utf8).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

extension WardriveSample {
    var isValidSurveyPoint: Bool {
        (-90...90).contains(latitude) && (-180...180).contains(longitude) &&
        horizontalAccuracy.isFinite && horizontalAccuracy >= 0 && timestamp.timeIntervalSince1970.isFinite &&
        (localSNR?.isFinite ?? true) && (remoteSNR?.isFinite ?? true) &&
        (nodeKeyHex.map { !$0.isEmpty && $0.allSatisfy(\.isHexDigit) } ?? true)
    }
}

struct WardriveSurvey: Identifiable {
    let id: UUID?
    let samples: [WardriveSample]
    let started: Date
    let scans: Int?
    let drops: Int
    let responders: Int

    static func summaries(_ samples: [WardriveSample]) -> [Self] {
        Dictionary(grouping: samples, by: \.surveyID).compactMap { id, rows in
            guard let started = rows.map(\.timestamp).min() else { return nil }
            let scans = rows.allSatisfy { $0.scanID != nil } ? Set(rows.compactMap(\.scanID)).count : nil
            return Self(id: id, samples: rows, started: started, scans: scans,
                        drops: rows.filter(\.isDrop).count,
                        responders: Set(rows.compactMap { $0.nodeKeyHex?.uppercased() }).count)
        }.sorted { $0.started > $1.started }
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
    private var surveyID = UUID()
    enum StorageIssue { case unreadable, recovered, unsaved, clearFailed }
    private(set) var storageIssue: StorageIssue?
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
        if store?.deviceProfileID == connection.profileID {
            self.connection = connection
            return
        }
        if isRunning { stop() }
        storageIssue = nil
        self.connection = connection
        let store = WardriveStore(deviceProfileID: connection.profileID)
        self.store = store
        samples = []
        reload()
    }

    func reload() {
        guard let store, !isRunning, storageIssue != .unsaved else { return }
        do {
            let history = try store.load()
            status = nil
            samples = history.samples
            storageIssue = history.recovered ? .recovered : nil
        } catch { storageIssue = .unreadable }
    }

    func retryStorage() {
        guard let store, !isRunning else { return }
        do {
            switch storageIssue {
            case .recovered: samples = try store.restorePrevious()
            case .unsaved: try store.save(samples)
            default: reload(); return
            }
            status = nil
            storageIssue = nil
        } catch {
            status = String(localized: "The survey could not be saved. The in-memory samples are still available for export.")
        }
    }

    func start() {
        guard !isRunning, store != nil, storageIssue == nil else { return }
        surveyID = UUID()
        scanCount = 0
        lastScanLocation = nil
        isRunning = true
        status = String(localized: "Waiting for a precise location…")
        location.requestAuthorization()
        location.setWardriveMode(true)
        location.startUpdating(reason: Self.locationReason)
        loopTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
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
        guard !isRunning, let store else { return }
        do {
            try store.clear()
            samples = []
            status = nil
            scanCount = 0
            storageIssue = nil
        } catch { storageIssue = .clearFailed }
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
        let source = connection?.currentSession
        await diagnostics.refreshStats()
        guard !Task.isCancelled, isRunning, let source, connection?.currentSession === source else { return }
        let noiseFloor = diagnostics.radioStats.map { Int($0.noiseFloor) }
        await diagnostics.discoverNodes()
        guard !Task.isCancelled, isRunning, connection?.currentSession === source else { return }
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
        let scanID = UUID()
        for var sample in newSamples {
            sample.surveyID = surveyID
            sample.scanID = scanID
            samples.append(sample)
        }
        do { try store?.save(samples) }
        catch {
            stop()
            storageIssue = .unsaved
            return
        }
        status = responders.isEmpty
            ? String(localized: "Last scan: no repeaters answered")
            : String(localized: "Last scan: \(responders.count) answered")
    }
}
