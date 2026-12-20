//
//  RadioSettingsValidatorTests.swift
//  SwiftMeshTests
//

import Testing
@testable import SwiftMesh

@Suite("RadioSettingsValidator")
struct RadioSettingsValidatorTests {
    private func validate(_ f: String, _ bw: String, _ sf: String, _ cr: String, _ tx: String, max: Int? = 22) -> Result<RadioSettings, RadioSettingsError> {
        RadioSettingsValidator.validate(frequency: f, bandwidth: bw, spreadingFactor: sf, codingRate: cr, txPower: tx, maxTxPowerDBm: max)
    }

    @Test("MeshCore's published EU and US defaults pass")
    func publishedDefaults() throws {
        let eu = try validate("869.618", "62.5", "8", "8", "14").get()
        #expect(eu == RadioSettings(frequencyMHz: 869.618, bandwidthKHz: 62.5, spreadingFactor: 8, codingRate: 8, txPowerDBm: 14))
        _ = try validate("910.525", "62.5", "7", "5", "22").get()
    }

    @Test("decimal-point typos in frequency are refused, not clamped")
    func frequencyTypos() {
        #expect(throws: RadioSettingsError.self) { try validate("91.5", "62.5", "8", "8", "14").get() }
        #expect(throws: RadioSettingsError.self) { try validate("8695.25", "62.5", "8", "8", "14").get() }
        #expect(throws: RadioSettingsError.self) { try validate("abc", "62.5", "8", "8", "14").get() }
    }

    @Test("only standard LoRa bandwidths are accepted")
    func bandwidths() throws {
        _ = try validate("869.5", "125", "8", "8", "14").get()
        _ = try validate("869.5", "31.25", "8", "8", "14").get()
        #expect(throws: RadioSettingsError.self) { try validate("869.5", "100", "8", "8", "14").get() }
        #expect(throws: RadioSettingsError.self) { try validate("869.5", "625", "8", "8", "14").get() }
    }

    @Test("spreading factor, coding rate and TX power ranges")
    func otherRanges() {
        #expect(throws: RadioSettingsError.self) { try validate("869.5", "62.5", "13", "8", "14").get() }
        #expect(throws: RadioSettingsError.self) { try validate("869.5", "62.5", "8", "4", "14").get() }
        #expect(throws: RadioSettingsError.self) { try validate("869.5", "62.5", "8", "8", "23", max: 22).get() }
        #expect(throws: RadioSettingsError.self) { try validate("869.5", "62.5", "8", "8", "-10").get() }
    }

    @Test("every problem is reported at once")
    func allProblems() {
        guard case let .failure(error) = validate("91.5", "100", "13", "4", "99") else {
            Issue.record("expected failure")
            return
        }
        #expect(error.problems.count == 5)
    }
}
