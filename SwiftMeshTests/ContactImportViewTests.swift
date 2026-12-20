//
//  ContactImportViewTests.swift
//  SwiftMeshTests
//

import Testing
import Foundation
@testable import SwiftMesh
import MeshCore

@Suite("ContactImportView.decodeCardData")
@MainActor
struct ContactImportViewTests {
    @Test("empty or whitespace-only input decodes to nil")
    func emptyInputIsNil() {
        #expect(ContactImportView.decodeCardData("") == nil)
        #expect(ContactImportView.decodeCardData("   \n\t  ") == nil)
    }

    @Test("plain hex string decodes directly")
    func plainHexDecodes() {
        let data = ContactImportView.decodeCardData("deadbeef")
        #expect(data == Data([0xDE, 0xAD, 0xBE, 0xEF]))
    }

    @Test("hex string with a URI scheme prefix decodes the payload after it")
    func hexWithSchemeDecodes() {
        let data = ContactImportView.decodeCardData("meshcore://deadbeef")
        #expect(data == Data([0xDE, 0xAD, 0xBE, 0xEF]))
    }

    @Test("base64 is not a real export format and correctly fails to decode")
    func base64DoesNotDecode() {
        // Confirmed against the vendored package's own response parser
        // (PacketParser.swift's `.contactURI` case, the code that actually
        // builds this string from the device's response): the export format
        // is always "meshcore://" + hex, never base64. A base64 string that
        // happens to contain no hex-invalid characters could still slip
        // through as (wrong) hex, so this uses one with a real base64-only
        // character ('/') to unambiguously prove base64 isn't attempted.
        let original = Data([1, 2, 3, 4, 5, 250, 251])
        let encoded = original.base64EncodedString()
        #expect(encoded.contains("/") || encoded.contains("+"), "test fixture should exercise a non-hex base64 character")
        #expect(ContactImportView.decodeCardData(encoded) == nil)
    }

    @Test("garbage input that isn't valid hex decodes to nil")
    func garbageInputIsNil() {
        #expect(ContactImportView.decodeCardData("not a card at all!! ***") == nil)
    }

    @Test("leading and trailing whitespace is trimmed before decoding")
    func whitespaceIsTrimmed() {
        let data = ContactImportView.decodeCardData("  deadbeef  \n")
        #expect(data == Data([0xDE, 0xAD, 0xBE, 0xEF]))
    }
}

@Suite("ContactLink.parse")
@MainActor
struct ContactLinkTests {
    /// Synthetic contact in the official MeshCore QR format.
    private let officialAppLink = "meshcore://contact/add?name=Example%20Relay%20Rptr&public_key=A1B2C3D4ABABABABABABABABABABABABABABABABABABABABABABABABABABABAB&type=2"

    @Test("official app contact/add link parses name, key and type")
    func officialAppLinkParses() throws {
        let link = try #require(ContactLink.parse(officialAppLink))
        guard case let .add(publicKey, name, type) = link else {
            Issue.record("expected .add, got \(link)")
            return
        }
        #expect(name == "Example Relay Rptr")
        #expect(type == .repeater)
        #expect(publicKey.count == 32)
        #expect(publicKey.hexString.uppercased() == "A1B2C3D4ABABABABABABABABABABABABABABABABABABABABABABABABABABABAB")
    }

    @Test("missing or unknown type falls back to chat")
    func unknownTypeIsChat() throws {
        let key = String(repeating: "ab", count: 32)
        let missing = try #require(ContactLink.parse("meshcore://contact/add?name=A&public_key=\(key)"))
        let sensor = try #require(ContactLink.parse("meshcore://contact/add?name=A&public_key=\(key)&type=4"))
        #expect(missing == .add(publicKey: Data(repeating: 0xAB, count: 32), name: "A", type: .chat))
        #expect(sensor == .add(publicKey: Data(repeating: 0xAB, count: 32), name: "A", type: .chat))
    }

    @Test("contact/add link with a short or missing key is rejected")
    func badKeyIsRejected() {
        #expect(ContactLink.parse("meshcore://contact/add?name=A&public_key=abcd&type=1") == nil)
        #expect(ContactLink.parse("meshcore://contact/add?name=A&type=1") == nil)
    }

    @Test("hex contact card links still parse as cards")
    func hexCardStillParses() {
        #expect(ContactLink.parse("meshcore://deadbeef") == .card(Data([0xDE, 0xAD, 0xBE, 0xEF])))
    }
}

@Suite("Adding a contact from a link")
@MainActor
struct ContactLinkAdderTests {
    private let exampleContact = "meshcore://contact/add?name=example.invalid&public_key=C0FFEE12CDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCD&type=1"

    @Test("a synthetic verification link parses with its name and type")
    func exampleContactLinkParses() throws {
        let link = try #require(ContactLink.parse(exampleContact))
        #expect(link.displayName == "example.invalid")
        #expect(link.typeTitle == "Companion")
        #expect(link.publicKey?.hexString.uppercased().hasPrefix("C0FFEE12") == true)
        #expect(ChannelLinkParsing.parse(exampleContact) == nil)
    }

    @Test("an unnamed link shows the start of its key")
    func unnamedLinkShowsKey() throws {
        let link = try #require(ContactLink.parse("meshcore://contact/add?public_key=C0FFEE12CDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCD&type=2"))
        #expect(link.displayName == "C0FFEE12")
        #expect(link.typeTitle == "Repeater")
    }

    @Test("failures are explained in words, not error dumps")
    func failureMessages() {
        let timeout = ContactLinkAdder.message(for: MeshCoreError.timeout)
        #expect(timeout.contains("didn't answer"))
        let full = ContactLinkAdder.message(for: MeshCoreError.deviceError(code: 3))
        #expect(full.contains("contact list is full"))
        #expect(!full.contains("deviceError"))
    }
}

@MainActor
@Suite("Contact snapshot replay")
struct ContactSnapshotReplayTests {
    @Test func mirrorsLiveChangesDuringLargeSnapshot() throws {
        let date = Date.now
        let contacts = (0..<512).map { index in
            let key = Data([UInt8(index / 256), UInt8(index % 256)] + Array(repeating: 0, count: 30))
            return MeshContact(id: String(index), publicKey: key, type: .chat, flags: [], outPathLength: 0,
                               outPath: Data(), advertisedName: "Radio", lastAdvertisement: date,
                               latitude: 0, longitude: 0, lastModified: date)
        }
        var mirrored = Dictionary(uniqueKeysWithValues: contacts.map { ($0.publicKey, $0) })
        let first = try #require(contacts.first)
        #expect(ContactSyncService.needsReplay(.contactDeleted(publicKey: first.publicKey), mirrored: &mirrored))
        #expect(ContactSyncService.needsReplay(.contact(first), mirrored: &mirrored))
        let redundant = contacts.dropFirst().filter { ContactSyncService.needsReplay(.contact($0), mirrored: &mirrored) }
        #expect(redundant.isEmpty)
        #expect(mirrored.isEmpty)
    }
}
