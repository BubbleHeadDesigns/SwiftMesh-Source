//
//  MeshLogAnalysisServiceTests.swift
//  SwiftMeshTests
//

import Foundation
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

@Suite("Bounded diagnostic storage")
struct PersistentLogStoreTests {
    private func withStore(_ body: (PersistentLogStore, URL) throws -> Void) throws {
        let key = "log-test-\(UUID())"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        UserDefaults.standard.set(1, forKey: key)
        defer {
            UserDefaults.standard.removeObject(forKey: key)
            try? FileManager.default.removeItem(at: root)
        }
        try body(PersistentLogStore(fileName: "test.log", maxFileSizeKey: key, directory: root),
                 root.appendingPathComponent("test.log"))
    }

    @Test("Log tail handles Unicode, empty lines, CRLF and an unterminated last record")
    func tail() throws {
        try withStore { store, url in
            #expect(store.loadLines(limit: 10).isEmpty)
            store.append("one\r\n\r\ntwo\n\n🛰")
            #expect(store.loadLines(limit: 2) == ["two", "🛰"])
            #expect(store.loadLines() == ["one", "two", "🛰"])
            #expect(store.loadLines(limit: 0).isEmpty)
            #expect(store.loadLines(limit: -1).isEmpty)
            try Data("old\n\nnew 🌎".utf8).write(to: url)
            #expect(store.loadLines(limit: 1) == ["new 🌎"])
        }
    }

    @Test("First write rotates oversized diagnostic batches on whole record boundaries")
    func firstRotation() throws {
        try withStore { store, url in
            let payload = String(repeating: "🛰", count: 1000)
            let lines = (0..<400).map { "\($0) \(payload)" }
            store.append(lines: lines)
            let kept = store.loadLines()
            #expect(!kept.isEmpty && kept.count < lines.count)
            #expect(kept == Array(lines.suffix(kept.count)))
            let bytes = try Data(contentsOf: url).count
            #expect(bytes <= 1024 * 1024 * 7 / 10)
            let large = String(repeating: "x", count: 800_000)
            store.append(large)
            let afterLarge = store.loadLines()
            #expect(afterLarge.count == 1)
            #expect(afterLarge.last == large)
            store.append("last")
            #expect(store.loadLines(limit: 2) == [large, "last"])
            let oversize = String(repeating: "x", count: 1_048_576)
            store.append(oversize)
            store.append(lines: ["next", oversize, "end"])
            let final = store.loadLines()
            #expect(final.count == 4)
            #expect(final.suffix(3) == ["last", "next", "end"])
            #expect(final.first == large)
        }
    }
}

@Suite("Local diagnostic evidence and conversation boundaries")
struct MeshAnalyzerConversationTests {
    typealias Service = MeshLogAnalysisService
    typealias Chat = MeshAnalyzerConversation

    @Test func structuredEvidence() {
        let device = DeviceWidgetSnapshot(profileID: "private-id", displayName: "private-name",
            isConnected: true, unreadCount: 12, lastMessagePreview: "private-preview",
            updatedAt: .now, contactCount: 7, repeaterCount: 3)
        let e = Service.evidence(lines: [
            "1:00 PM event=connectionStateChanged state=disconnected",
            "1:01 PM event=connectionStateChanged state=reconnecting attempt=1",
            "1:02 PM event=connectionStateChanged state=failed",
            "1:03 PM event=telemetryResponse",
            "1:04 PM event=parseFailure",
            "1:05 PM event=loginFailed",
            "1:06 PM event=sendFailed",
            "1:07 PM rx route=direct payload=text snr=3.5 rssi=- hash=private-hash",
            #"{"level":"reply","text":"private-text rx snr=4 rssi=-90 event=error state=failed","sourcePublicKeyPrefix":"private-key"}"#,
            #"{"level":"telemetry","text":"requested telemetry for private-name"}"#,
            #"{"level":"telemetryResponse","text":"private-reading"}"#,
            #"{"level":"status","text":"status request failed: private-failure"}"#,
            #"{"level":"error","text":"private-body"}"#,
            "{malformed event=error",
            "1:08 PM event=ok"
        ], snapshots: [device])
        #expect(e.lineCount == 15)
        #expect(e.radioEvents == 1 && e.telemetry == 2)
        #expect(e.connectionErrors == 1 && e.reconnects == 1 && e.disconnects == 1)
        #expect(e.sendErrors == 1 && e.parseErrors == 1 && e.otherErrors == 3)
        #expect(e.totalErrors == 6)
        #expect(e.snrSamples == [3.5] && e.rssiSamples.isEmpty)
        #expect(e.signal.contains("One SNR reading of 3.5 dB") && e.signal.contains("No RSSI"))
        #expect(e.text.contains("7 contacts including 3 repeaters, 12 unread"))
        #expect(!e.text.contains("private-"))
    }

    @Test func independentSignalMeasurements() {
        let e = Service.evidence(lines: [
            "rx route=direct snr=- rssi=-110",
            "rx route=direct badsnr=8 snr=nan rssi=-100",
            "rx route=direct snr=inf rssi=9223372036854775807",
            "rx route=direct snr=1e300 rssi=-",
            "rx route=direct snr= rssi=-"
        ], snapshots: [])
        #expect(e.radioEvents == 5 && e.snrSamples.isEmpty)
        #expect(e.rssiSamples == [-110, -100])
        #expect(e.signal.contains("-105.0 dBm"))
        #expect(Service.token("snr=", in: "badsnr=12") == nil)
        #expect(Service.token("snr=", in: "snr=\tother=11") == nil)
    }

    @Test func optInAndRefresh() async throws {
        let enabled = LockedValue(false)
        let source = LockedValue(["event=parseFailure"])
        let loads = LockedValue(0)
        func start() -> Chat {
            Chat(enabled: { enabled.value == true }, load: {
                loads.value = (loads.value ?? 0) + 1
                return Service.evidence(lines: source.value ?? [], snapshots: [])
            }, useModel: false)
        }
        let first = start()
        let denied = await first.reply(to: "errors")
        #expect(denied == nil && loads.value == 0)
        enabled.value = true
        let empty = await first.reply(to: "  \n")
        #expect(empty == nil && loads.value == 0)
        let answer = await first.reply(to: "errors", topic: .errors)
        let a = try #require(answer)
        #expect(!a.usedModel && a.text == a.evidence.errors && a.evidence.totalErrors == 1)
        source.value = ["event=connectionStateChanged state=reconnecting"]
        let followUp = await first.reply(to: "connections", topic: .connections)
        #expect(followUp?.text == a.evidence.connections)
        #expect(followUp?.evidence.capturedAt == a.evidence.capturedAt)
        #expect(loads.value == 1)
        let fresh = await start().reply(to: "status")
        #expect(fresh?.evidence.reconnects == 1 && fresh?.evidence.totalErrors == 0)
        #expect(fresh?.text == fresh?.evidence.text && loads.value == 2)
        enabled.value = false
        let blocked = await first.reply(to: "again")
        #expect(blocked == nil && loads.value == 2)
    }

    @Test func revokeDuringCapture() async {
        let enabled = LockedValue(true)
        let chat = Chat(enabled: { enabled.value == true }, load: {
            enabled.value = false
            return Service.evidence(lines: ["event=error"], snapshots: [])
        }, useModel: false)
        let reply = await chat.reply(to: "errors")
        #expect(reply == nil)
    }
}
