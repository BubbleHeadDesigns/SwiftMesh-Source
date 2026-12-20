//
//  MeshLogAnalysisServiceTests.swift
//  SwiftMeshTests
//

import Testing
@testable import SwiftMesh

@Suite("MeshLogAnalysisService signal-quality parsing")
struct MeshLogAnalysisServiceTests {
    @Test("extracts a numeric value from a key=value token")
    func extractsNumericToken() {
        let line = "12:00:00 rx route=direct payload=text snr=4.5 rssi=-92 hash=abc123"
        #expect(MeshLogAnalysisService.token("snr=", in: line) == "4.5")
        #expect(MeshLogAnalysisService.token("rssi=", in: line) == "-92")
    }

    @Test("a missing value reported as a bare dash is nil, not the literal dash")
    func dashPlaceholderIsNil() {
        let line = "12:00:00 rx route=direct payload=text snr=- rssi=-92 hash=abc123"
        #expect(MeshLogAnalysisService.token("snr=", in: line) == nil)
        #expect(MeshLogAnalysisService.token("rssi=", in: line) == "-92")
    }

    @Test("a key that never appears in the line is nil")
    func missingKeyIsNil() {
        let line = "12:00:00 event=reconnect"
        #expect(MeshLogAnalysisService.token("snr=", in: line) == nil)
    }

    @Test("summarizing an empty sample set returns nil")
    func summarizeEmptyIsNil() {
        #expect(MeshLogAnalysisService.summarize([Double]()) == nil)
        #expect(MeshLogAnalysisService.summarize([Int]()) == nil)
    }

    @Test("summarizes min/max/average across a real spread of SNR samples")
    func summarizeDoubleSamples() {
        let summary = MeshLogAnalysisService.summarize([2.0, 4.0, 6.0])
        #expect(summary?.min == 2.0)
        #expect(summary?.max == 6.0)
        #expect(summary?.avg == 4.0)
    }

    @Test("summarizes min/max/average across a real spread of RSSI samples")
    func summarizeIntSamples() {
        let summary = MeshLogAnalysisService.summarize([-100, -90, -80])
        #expect(summary?.min == -100)
        #expect(summary?.max == -80)
        #expect(summary?.avg == -90)
    }

    @Test("a single sample summarizes to itself in every field")
    func summarizeSingleSample() {
        let summary = MeshLogAnalysisService.summarize([3.5])
        #expect(summary?.min == 3.5)
        #expect(summary?.max == 3.5)
        #expect(summary?.avg == 3.5)
    }
}
