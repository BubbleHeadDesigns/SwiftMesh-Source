//
//  ModelSaveNotification.swift
//  SwiftMesh
//
//  Which models a `ModelContext.didSave` notification touched. Several
//  screens refresh on every save; most saves (a heatmap sample, a
//  telemetry reading, an RX-log row) change nothing they show.
//

import Foundation
import SwiftData

extension Notification {
    /// Entity names of the models this save inserted, updated or deleted;
    /// empty when the notification carries no identifiers.
    var savedEntityNames: Set<String> {
        var names = Set<String>()
        for key in [ModelContext.NotificationKey.insertedIdentifiers, .updatedIdentifiers, .deletedIdentifiers] {
            let ids = (userInfo?[key.rawValue] as? [PersistentIdentifier]) ?? (userInfo?[key] as? [PersistentIdentifier]) ?? []
            for id in ids { names.insert(id.entityName) }
        }
        return names
    }

    /// True when the save touched one of `entities`, or when it can't tell
    /// (no identifiers), so a listener never misses a relevant change.
    func touchesSavedEntities(_ entities: Set<String>) -> Bool {
        let names = savedEntityNames
        return names.isEmpty || !names.isDisjoint(with: entities)
    }
}

extension Notification {
    // Keep in sync with UnreadCounter and DeviceHub.makeStatusSnapshots.
    private static let unreadEntities: Set<String> = ["PersistedMessage", "PersistedChannel", "MutedPeer"]
    private static let statusEntities = unreadEntities.union(["PersistedContact", "DeviceProfile"])

    var affectsUnreadCounts: Bool { touchesSavedEntities(Self.unreadEntities) }
    var affectsStatusSnapshots: Bool { touchesSavedEntities(Self.statusEntities) }
}
