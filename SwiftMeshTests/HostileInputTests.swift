//
//  HostileInputTests.swift
//  SwiftMeshTests
//
//  Files and URLs that come from someone else: rosters, backups and
//  custom map tile templates. Each must be refused or sanitized, never
//  crash and never write more than it claims.
//

import Testing
import Foundation
import SwiftData
@testable import SwiftMesh

@Suite("Roster import with untrusted files")
@MainActor
struct RosterHostileInputTests {
    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer(
            for: PersistedContact.self, PersistedChannel.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        return ModelContext(container)
    }

    private func roster(version: Int = 1, contacts: String, channels: String) -> Data {
        Data("""
        {
          "version": \(version),
          "createdAt": "2026-01-01T00:00:00Z",
          "companionName": "Field Kit",
          "contacts": [\(contacts)],
          "channels": [\(channels)]
        }
        """.utf8)
    }

    private func contact(key: String, name: String = "Node") -> String {
        """
        {"publicKeyHex": "\(key)", "typeRawValue": 1, "advertisedName": "\(name)",
         "lastAdvertisement": "2026-01-01T00:00:00Z", "lastModified": "2026-01-01T00:00:00Z",
         "latitude": 0, "longitude": 0, "outPathLength": 255, "outPathHex": ""}
        """
    }

    @Test("garbage bytes are refused")
    func garbageIsRefused() throws {
        let context = try makeContext()
        #expect(throws: (any Error).self) {
            try RosterTransferService.preview(Data([0xFF, 0x00, 0x7B]), into: "p", context: context)
        }
    }

    @Test("an oversized file is refused before decoding")
    func oversizedIsRefused() throws {
        let context = try makeContext()
        let huge = Data(repeating: 0x20, count: 5_000_001)
        #expect(throws: (any Error).self) {
            try RosterTransferService.preview(huge, into: "p", context: context)
        }
    }

    @Test("an unknown roster version is refused")
    func unknownVersionIsRefused() throws {
        let context = try makeContext()
        let data = roster(version: 99, contacts: "", channels: "")
        #expect(throws: (any Error).self) {
            try RosterTransferService.preview(data, into: "p", context: context)
        }
    }

    @Test("malformed keys and short channel secrets are skipped, valid entries counted")
    func malformedEntriesAreSkipped() throws {
        let context = try makeContext()
        let validKey = String(repeating: "ab", count: 32)
        let data = roster(
            contacts: [
                contact(key: validKey),
                contact(key: "abcd"),                                   // too short
                contact(key: String(repeating: "zz", count: 32)),       // not hex
                contact(key: validKey.uppercased())                     // duplicate of the first
            ].joined(separator: ","),
            channels: """
            {"index": 1, "name": "Short", "secretHex": "0102"},
            {"index": 2, "name": "Team", "secretHex": "\(String(repeating: "11", count: 16))"}
            """
        )
        let preview = try RosterTransferService.preview(data, into: "p", context: context)
        #expect(preview.newContacts == 1)
        #expect(preview.invalidContactsSkipped == 2)
        #expect(preview.existingContactsSkipped == 1)
        #expect(preview.newChannels == 1)
    }
}

@Suite("Backup summary with untrusted files")
@MainActor
struct BackupHostileInputTests {
    @Test("garbage and empty data are refused")
    func garbageIsRefused() {
        #expect(throws: (any Error).self) { try AppBackupService.summary(for: Data()) }
        #expect(throws: (any Error).self) { try AppBackupService.summary(for: Data("not a backup".utf8)) }
        #expect(throws: (any Error).self) { try AppBackupService.summary(for: Data("{}".utf8)) }
    }
}

@Suite("Custom tile source validation")
@MainActor
struct CustomTileSourceValidationTests {
    private func validate(_ url: String) -> CustomTileSourceStore.ValidationError? {
        CustomTileSourceStore.validate(name: "Test", urlTemplate: url)
    }

    @Test("a normal HTTPS XYZ template is accepted")
    func acceptsNormalTemplate() {
        #expect(validate("https://tiles.example.org/{z}/{x}/{y}.png") == nil)
        #expect(validate("https://tiles.example.org/{z}/{x}/{y}@{scale}x.png") == nil)
    }

    @Test("plain HTTP is refused")
    func refusesHTTP() {
        #expect(validate("http://tiles.example.org/{z}/{x}/{y}.png") == .notHTTPS)
    }

    @Test("missing placeholders are refused")
    func refusesMissingPlaceholders() {
        #expect(validate("https://tiles.example.org/{z}/{x}.png") == .missingPlaceholders)
    }

    @Test("subdomain and other unknown placeholders are refused")
    func refusesUnknownPlaceholders() {
        #expect(validate("https://{s}.tiles.example.org/{z}/{x}/{y}.png") == .unsupportedPlaceholder)
    }

    @Test("spaces and an empty host are refused")
    func refusesMalformedURL() {
        #expect(validate("https://tiles example.org/{z}/{x}/{y}.png") == .invalidURL)
        #expect(validate("https:///{z}/{x}/{y}.png") == .invalidURL)
    }

    @Test("an empty name is refused")
    func refusesEmptyName() {
        #expect(CustomTileSourceStore.validate(name: "  ", urlTemplate: "https://a.example/{z}/{x}/{y}") == .emptyName)
    }
}
