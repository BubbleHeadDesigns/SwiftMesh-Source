//
//  WatchStatusSnapshotStore.swift
//  SwiftMesh
//
//  Compiled into both SwiftMeshWatch and SwiftMeshWatchWidgets — the Watch
//  complication runs in its own WidgetKit extension process with no
//  WatchConnectivity session of its own, so it can't ask the phone
//  directly. WatchConnectivityClient persists the latest WatchStatusSummary
//  it receives here; the complication just reads the file. Same rationale
//  as WidgetSnapshot.swift on the iOS side, one level further removed:
//  phone → WatchConnectivity → SwiftMeshWatch → this App-Group file →
//  SwiftMeshWatchWidgets.
//

import Foundation

public enum WatchStatusSnapshotStore {
    /// Must match the App Group entitlement on both SwiftMeshWatch and
    /// SwiftMeshWatchWidgets (project.yml). Reuses the same identifier the
    /// iOS app/widgets pair uses — App Group containers are local to one
    /// device's sandbox, so there's no cross-device collision in sharing
    /// the string between the phone and the Watch.
    public static let appGroupID = "group.dev.swiftmesh.mesh"
    private static let fileName = "watch-status-snapshot.json"

    private static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }

    public static func save(_ snapshot: WatchStatusSummary) {
        guard let dir = containerURL, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: dir.appendingPathComponent(fileName), options: .atomic)
    }

    public static func load() -> WatchStatusSummary? {
        guard let dir = containerURL, let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)) else { return nil }
        return try? JSONDecoder().decode(WatchStatusSummary.self, from: data)
    }
}
