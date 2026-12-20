//
//  PersistedContact+MeshContact.swift
//  SwiftMesh
//

import Foundation
import MeshCore

extension PersistedContact {
    /// The package's contact value rebuilt from this local mirror row, for
    /// APIs that take a full `MeshContact` (path, type) rather than a key.
    /// Nil when the stored key doesn't decode to 32 bytes.
    var meshContact: MeshContact? {
        guard let publicKey = Data(hexString: publicKeyHex), publicKey.count == 32 else { return nil }
        return MeshContact(
            id: publicKeyHex.lowercased(),
            publicKey: publicKey,
            type: ContactType(rawValue: typeRawValue) ?? .chat,
            typeRawValue: typeRawValue,
            flags: ContactFlags(rawValue: flagsRawValue),
            outPathLength: outPathLength,
            outPath: Data(hexString: outPathHex) ?? Data(),
            advertisedName: advertisedName,
            lastAdvertisement: lastAdvertisement,
            latitude: latitude,
            longitude: longitude,
            lastModified: lastModified
        )
    }
}
