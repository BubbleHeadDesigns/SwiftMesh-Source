//
//  UserFacingErrorTests.swift
//  SwiftMeshTests
//
//  Errors shown on screen are words, not Swift descriptions like
//  "CancellationError()" or "deviceError(code: 3)".
//

import Foundation
import MeshCore
import Testing
@testable import SwiftMesh

@Suite("User-facing error text")
struct UserFacingErrorTests {
    @Test("cancellation is recognised and never shown as a raw type name")
    func cancellation() {
        #expect(CancellationError().isCancellation)
        #expect(URLError(.cancelled).isCancellation)
        #expect(!MeshCoreError.timeout.isCancellation)
        #expect(!CancellationError().userMessage.contains("CancellationError"))
    }

    @Test("MeshCore errors read as sentences")
    func meshCoreErrors() {
        #expect(MeshCoreError.timeout.userMessage.contains("didn't answer"))
        #expect(MeshCoreError.bluetoothPoweredOff.userMessage == "Bluetooth is turned off")
        let tableFull = MeshCoreError.deviceError(code: 3).userMessage
        #expect(!tableFull.contains("deviceError"))
        #expect(MeshTransportError.deviceNotFound.userMessage.contains("wasn't found"))
    }

    @Test("a sentence starts with a capital and ends with a full stop")
    func sentenceForm() {
        #expect(MeshCoreError.bluetoothPoweredOff.userSentence == "Bluetooth is turned off.")
        #expect(MeshCoreError.timeout.userSentence.hasPrefix("The node"))
    }

    @Test("system errors keep their own localized description")
    func systemErrors() {
        let error = NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError)
        #expect(error.userMessage == error.localizedDescription)
        #expect(URLError(.notConnectedToInternet).userMessage.contains("internet"))
    }

    @Test("an unknown error still says something went wrong")
    func unknownError() {
        struct Odd: Error {}
        #expect(Odd().userMessage.hasPrefix("something went wrong"))
    }
}

@Suite("Avatar initials and distances")
@MainActor
struct NodeLabelFormattingTests {
    @Test("punctuation is skipped when picking initials")
    func initialsSkipPunctuation() {
        #expect(InitialsAvatar.initials(for: "Maya (Capitol Hill)") == "MC")
        #expect(InitialsAvatar.initials(for: "Tom - Ballard") == "TB")
        #expect(InitialsAvatar.initials(for: "KF4VE") == "KF")
    }

    @Test("distances show at most one decimal")
    func distancePrecision() {
        let text = GeoMath.formattedDistance(50_000)
        let digits = text.split(whereSeparator: { !$0.isNumber && $0 != "." && $0 != "," })
        #expect(digits.allSatisfy { part in
            guard let separator = part.firstIndex(where: { $0 == "." || $0 == "," }) else { return true }
            return part.distance(from: separator, to: part.endIndex) <= 2
        }, "got \(text)")
    }
}
