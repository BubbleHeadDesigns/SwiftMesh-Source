//
//  ChannelRenameSecretTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
import MeshCore
@testable import SwiftMesh

@Suite("Channel rename keeps private keys")
@MainActor
struct ChannelRenameSecretTests {
    @Test("a private (random) key is preserved across rename")
    func privateKeyPreserved() {
        let secret = Data((0..<16).map { UInt8($0 * 7 + 3) })
        let channel = PersistedChannel(deviceProfileID: "p", index: 1, name: "Family", secretHex: secret.hexString)
        guard case let .explicit(kept) = ChannelsManageView.secretPreservedAcrossRename(channel) else {
            Issue.record("expected the existing private key to be kept")
            return
        }
        #expect(kept == secret)
    }

    @Test("a name-derived (hashtag) key re-derives from the new name")
    func nameDerivedRederives() {
        let derived = ChannelSecret.deriveFromName.secretData(channelName: "#hiking")
        let channel = PersistedChannel(deviceProfileID: "p", index: 2, name: "#hiking", secretHex: derived.hexString)
        guard case .deriveFromName = ChannelsManageView.secretPreservedAcrossRename(channel) else {
            Issue.record("expected a name-derived key to follow the new name")
            return
        }
    }

    @Test("create-private secrets are 16 random bytes and not name-derived")
    func randomSecret() {
        let a = ChannelAddOptionsView.randomChannelSecret()
        let b = ChannelAddOptionsView.randomChannelSecret()
        #expect(a.count == 16)
        #expect(a != b)
        #expect(a != ChannelSecret.deriveFromName.secretData(channelName: "Family"))
    }
}
