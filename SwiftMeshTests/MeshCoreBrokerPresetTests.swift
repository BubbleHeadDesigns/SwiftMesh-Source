//
//  MeshCoreBrokerPresetTests.swift
//  SwiftMeshTests
//

import Testing
@testable import SwiftMesh

@Suite("MeshCoreBrokerPreset")
struct MeshCoreBrokerPresetTests {
    @Test("device-signing username is v1_ plus the uppercased hex public key")
    func deviceSigningUsernameUppercasesAndPrefixes() {
        let username = MeshCoreBrokerPreset.deviceSigningUsername(publicKeyHex: "ab01cd23")
        #expect(username == "v1_AB01CD23")
    }

    @Test("each preset keeps its documented WebSocket path")
    func webSocketPaths() {
        for preset: MeshCoreBrokerPreset in [.letsMeshUS, .letsMeshEU, .meshMapper, .coloradoMesh] {
            #expect(preset.connection.wsPath == "/ws")
        }
        for preset: MeshCoreBrokerPreset in [.meshOMatic, .waev, .meshatSE, .meshCoreCAPrimary, .meshCoreCABackup, .eastMesh] {
            #expect(preset.connection.wsPath == "/mqtt")
        }
    }

    @Test("LetsMesh uses a 60 s keepalive, MeshOMatic 55 s, the rest 30 s")
    func keepAliveDefaults() {
        #expect(MeshCoreBrokerPreset.letsMeshUS.connection.keepAliveSeconds == 60)
        #expect(MeshCoreBrokerPreset.letsMeshEU.connection.keepAliveSeconds == 60)
        #expect(MeshCoreBrokerPreset.meshOMatic.connection.keepAliveSeconds == 55)
        for preset: MeshCoreBrokerPreset in [.meshMapper, .coloradoMesh, .waev, .meshatSE, .meshCoreCAPrimary, .meshCoreCABackup, .eastMesh] {
            #expect(preset.connection.keepAliveSeconds == 30)
        }
    }

    @Test("every named preset but EastMesh has a confirmed host; Custom has none")
    func hosts() {
        #expect(MeshCoreBrokerPreset.meshOMatic.connection.host == "us-east.meshomatic.net")
        #expect(MeshCoreBrokerPreset.letsMeshEU.connection.host == "mqtt-eu-v1.letsmesh.net")
        #expect(MeshCoreBrokerPreset.eastMesh.connection.host == nil)
        #expect(MeshCoreBrokerPreset.custom.connection.host == nil)
        for preset in MeshCoreBrokerPreset.allCases where preset != .eastMesh && preset != .custom {
            let host = preset.connection.host
            #expect(host != nil && host?.contains(" ") == false && host?.contains("/") == false)
        }
    }

    @Test("every named preset links to its operator over https")
    func websites() {
        #expect(MeshCoreBrokerPreset.custom.websiteURL == nil)
        for preset in MeshCoreBrokerPreset.allCases where preset != .custom {
            #expect(preset.websiteURL?.scheme == "https")
        }
    }
}
