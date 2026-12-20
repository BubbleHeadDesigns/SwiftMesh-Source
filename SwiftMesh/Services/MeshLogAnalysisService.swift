//
//  MeshLogAnalysisService.swift
//  SwiftMesh
//
//  Local-first mesh diagnostics analysis. Deterministic counters always run;
//  Apple Foundation Models optionally turn that evidence into a short report,
//  or answer a free-form question about it. Both draw from data that's
//  readable with no live session — retained log files and the widget
//  snapshot each connected device already writes on every state change —
//  since a Siri request can arrive with the app not in the foreground.
//

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

struct MeshLogAnalysis: Sendable {
    let generatedAt: Date
    let logEntryCount: Int
    let radioEventCount: Int
    let errorCount: Int
    let reconnectCount: Int
    let telemetryCount: Int
    let deviceCount: Int
    let connectedDeviceCount: Int
    let totalUnreadCount: Int
    let totalContactCount: Int
    let totalRepeaterCount: Int
    let report: String
    let modelStatus: String

    var spokenSummary: String {
        let parts = [
            "Mesh health: \(connectedDeviceCount) of \(deviceCount) devices connected",
            "\(totalUnreadCount) unread messages",
            "\(totalContactCount) known contacts including \(totalRepeaterCount) repeaters",
            "\(radioEventCount) radio events",
            "\(telemetryCount) telemetry events",
            "\(errorCount) errors",
            "and \(reconnectCount) reconnect events"
        ]
        return parts.joined(separator: ", ") + ". " + report
    }
}

actor MeshLogAnalysisService {
    static let shared = MeshLogAnalysisService()

    nonisolated static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: MeshLogStorage.siriAnalysisEnabledKey)
    }

    /// Deterministic mesh-log/device evidence plus its already-summarized
    /// counters, shared by both `analyze()` (a canned health report) and
    /// `answer(question:)` (free-form Q&A grounded in the same facts) so the
    /// two never drift apart on what "the evidence" actually contains.
    private struct Evidence {
        let text: String
        let lineCount: Int
        let radioEvents: Int
        let telemetry: Int
        let connectionErrors: Int
        let parseErrors: Int
        let sendErrors: Int
        let otherErrors: Int
        let reconnects: Int
        /// Parsed straight from retained `rx route=... snr=X rssi=Y` log
        /// lines (see DiagnosticsService.formattedLogLine) — real numbers
        /// from real received packets, not a guess. Deliberately NOT
        /// sourced from PersistedRxLogEntry: that table is scoped to path
        /// correlation and prunes matched/expired rows quickly (see its
        /// own doc comment), so it isn't a stable signal-quality history
        /// the way the retained log text file is.
        let snrSamples: [Double]
        let rssiSamples: [Int]
        var totalErrors: Int { connectionErrors + parseErrors + sendErrors + otherErrors }
    }

    func analyze() async -> MeshLogAnalysis {
        guard Self.isEnabled else { return Self.disabledAnalysis() }

        let evidence = buildEvidence()
        let snapshots = LiveStatusSnapshots.current()
        let deviceCount = snapshots.count
        let connectedDeviceCount = snapshots.filter(\.isConnected).count
        let totalUnread = snapshots.reduce(0) { $0 + $1.unreadCount }
        let totalContacts = snapshots.reduce(0) { $0 + $1.contactCount }
        let totalRepeaters = snapshots.reduce(0) { $0 + $1.repeaterCount }

        let deterministic = Self.deterministicSummary(evidence: evidence, snapshots: snapshots)
        let instructions = "You analyze MeshCore mesh-radio diagnostics for a SwiftMesh user. Use only the supplied evidence. Do not infer repeater delivery where none is observed. Give a concise plain-language health summary, name notable failures by category, and suggest one practical next check."
        let generated = await generateNarrative(from: evidence.text, instructions: instructions, fallback: deterministic)

        return MeshLogAnalysis(
            generatedAt: .now,
            logEntryCount: evidence.lineCount,
            radioEventCount: evidence.radioEvents,
            errorCount: evidence.totalErrors,
            reconnectCount: evidence.reconnects,
            telemetryCount: evidence.telemetry,
            deviceCount: deviceCount,
            connectedDeviceCount: connectedDeviceCount,
            totalUnreadCount: totalUnread,
            totalContactCount: totalContacts,
            totalRepeaterCount: totalRepeaters,
            report: generated.report,
            modelStatus: generated.status
        )
    }

    /// Answers an arbitrary question grounded in the same evidence
    /// `analyze()` builds. Genuinely needs Apple Intelligence — there's no
    /// deterministic fallback for an open-ended question the way there is
    /// for a fixed health summary — so `AskAboutMeshIntent` only offers this
    /// where `SystemLanguageModel` is actually available; this still handles
    /// unavailability gracefully rather than assuming its caller checked.
    func answer(question: String) async -> String {
        guard Self.isEnabled else {
            return "Siri and on-device mesh analysis are disabled in SwiftMesh Settings."
        }
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Ask a specific question, like \"how many repeaters do I know about\" or \"were there any errors recently.\""
        }
        let evidence = buildEvidence()
        let snapshots = LiveStatusSnapshots.current()
        let deterministic = Self.deterministicSummary(evidence: evidence, snapshots: snapshots)
        let instructions = "You answer a SwiftMesh user's question about their own MeshCore mesh-radio diagnostics. Use only the supplied evidence; if it doesn't answer the question, say so plainly rather than guessing. Do not infer repeater delivery where none is observed. Answer in one or two sentences, suitable to be read aloud."
        let prompt = "Evidence:\n\(evidence.text)\n\nQuestion: \(trimmed)"
        let generated = await generateNarrative(from: prompt, instructions: instructions, fallback: deterministic)
        guard generated.usedModel else {
            return "Answering open-ended questions needs Apple Intelligence, which isn't available right now. Here's what's on record instead: \(deterministic)"
        }
        return generated.report
    }

    /// Summarizes a batch of not-yet-read chat messages so a person can
    /// catch up without reading each one ("Catch Me Up" in ChatDetailView's
    /// toolbar). Each line is already formatted "sender: text" by the
    /// caller — this service only ever sees chat content already on
    /// screen, never a network round trip, matching `answer(question:)`'s
    /// privacy story and its same `Self.isEnabled` opt-in gate.
    func summarizeUnread(transcript: [String]) async -> String {
        guard Self.isEnabled else {
            return "Siri and on-device mesh analysis are disabled in SwiftMesh Settings."
        }
        guard !transcript.isEmpty else {
            return "No unread messages to summarize."
        }
        let deterministic = "\(transcript.count) unread message\(transcript.count == 1 ? "" : "s")."
        let instructions = "You summarize a backlog of unread MeshCore mesh-radio chat messages for a SwiftMesh user who hasn't read them yet. Use only the supplied messages; do not invent context that isn't there. Summarize what was discussed in two or three sentences, calling out anything that looks urgent or needs a reply."
        let prompt = "Unread messages, oldest first:\n\(transcript.joined(separator: "\n"))"
        let generated = await generateNarrative(from: prompt, instructions: instructions, fallback: deterministic)
        guard generated.usedModel else {
            return "Summarizing needs Apple Intelligence, which isn't available right now. \(deterministic)"
        }
        return generated.report
    }

    /// Type-erased so this stored property compiles regardless of platform/
    /// OS version — `LanguageModelSession` itself carries an iOS 26/macOS 26
    /// availability annotation from Apple, which a stored property can't
    /// pick up the way a local variable inside an `if #available` block
    /// can. Cast back to `LanguageModelSession` at each use site, still
    /// inside the same availability check.
    private var conversationSessionBox: Any?

    /// Starts a fresh conversation the next time `converse(_:)` runs —
    /// called when the in-app Mesh Analyzer chat's "New Conversation"
    /// button is tapped, so stale evidence from an earlier chat (and the
    /// model's memory of it) doesn't leak into a new one.
    func resetConversation() {
        conversationSessionBox = nil
    }

    /// True multi-turn conversation, unlike `answer(question:)` above:
    /// that creates a fresh `LanguageModelSession` on every call (fine for
    /// Siri, where there's no reliable continuity between separate
    /// invocations anyway), while this keeps the same session across
    /// calls so a follow-up like "why did that happen?" has the prior
    /// exchange as real context. The evidence is captured once, at the
    /// start of the conversation, in the session's instructions — it is
    /// NOT refreshed on later turns, so a long-running chat can drift from
    /// what's actually happening now; `resetConversation()` is how the
    /// user gets current evidence again.
    func converse(_ message: String) async -> String {
        guard Self.isEnabled else {
            return "Siri and on-device mesh analysis are disabled in SwiftMesh Settings."
        }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Ask something about your mesh, like \"how many repeaters do I know about\" or \"how's my signal quality been?\""
        }

        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let session: LanguageModelSession
            if let existing = conversationSessionBox as? LanguageModelSession {
                session = existing
            } else {
                let model = SystemLanguageModel.default
                guard model.isAvailable else {
                    let deterministic = Self.deterministicSummary(evidence: buildEvidence(), snapshots: LiveStatusSnapshots.current())
                    return "Apple Intelligence is unavailable or disabled right now, so I can't have a conversation about your logs. Here's what's on record: \(deterministic)"
                }
                let evidence = buildEvidence()
                let instructions = """
                You are a conversational assistant answering a SwiftMesh user's questions about their own MeshCore mesh-radio diagnostics, across multiple turns in one ongoing conversation. Use only the evidence below, captured once at the start of this conversation — it is not refreshed on later turns, so if the user seems to want up-to-date evidence, tell them to start a new conversation. Do not infer repeater delivery where none is observed. Keep answers concise and conversational.

                Evidence:
                \(evidence.text)
                """
                let newSession = LanguageModelSession(model: model, instructions: instructions)
                session = newSession
                conversationSessionBox = newSession
            }
            do {
                let response = try await session.respond(to: trimmed)
                return response.content
            } catch {
                return "I couldn't process that — try rephrasing it, or start a new conversation."
            }
        }
        #endif
        let deterministic = Self.deterministicSummary(evidence: buildEvidence(), snapshots: LiveStatusSnapshots.current())
        return "Conversational mesh analysis needs Apple Intelligence, which this device or OS version doesn't support. Here's what's on record instead: \(deterministic)"
    }

    private static func disabledAnalysis() -> MeshLogAnalysis {
        MeshLogAnalysis(
            generatedAt: .now,
            logEntryCount: 0, radioEventCount: 0, errorCount: 0, reconnectCount: 0, telemetryCount: 0,
            deviceCount: 0, connectedDeviceCount: 0, totalUnreadCount: 0, totalContactCount: 0, totalRepeaterCount: 0,
            report: "Siri and on-device mesh analysis are disabled in SwiftMesh Settings.",
            modelStatus: "Enable the optional integration to analyze retained logs."
        )
    }

    private func buildEvidence() -> Evidence {
        let lines = PersistentLogStore.loadAllKnownLogLines()
        let normalized = lines.map { $0.lowercased() }
        let radioEvents = normalized.filter { $0.contains(" rx ") }.count
        let telemetry = normalized.filter { $0.contains("telemetry") }.count
        // Connection changes are logged as "event=connectionStateChanged
        // state=<name>" (see DiagnosticsService.formattedLogLine).
        let reconnects = normalized.filter { $0.contains("state=reconnecting") }.count

        // Categorized rather than one flat "error" bucket, so a report can
        // say what actually went wrong instead of just how many times
        // something did. Each line counts toward at most one category,
        // checked most-specific first, so the categories sum to the same
        // total the old flat count would have given.
        var connectionErrors = 0, parseErrors = 0, sendErrors = 0, otherErrors = 0
        var snrSamples: [Double] = []
        var rssiSamples: [Int] = []
        for line in normalized {
            if line.contains("state=disconnected") || line.contains("state=failed") {
                connectionErrors += 1
            } else if line.contains("parsefailure") || line.contains("decode") {
                parseErrors += 1
            } else if line.contains("send") && (line.contains("failed") || line.contains("error")) {
                sendErrors += 1
            } else if line.contains("error") || line.contains("failed") {
                otherErrors += 1
            }
            if line.hasPrefix("rx ") || line.contains(" rx ") {
                if let snr = Self.token("snr=", in: line).flatMap(Double.init) {
                    snrSamples.append(snr)
                }
                if let rssi = Self.token("rssi=", in: line).flatMap(Int.init) {
                    rssiSamples.append(rssi)
                }
            }
        }

        let signalLine: String = if let snrSummary = Self.summarize(snrSamples), let rssiSummary = Self.summarize(rssiSamples) {
            "- Received-packet signal quality: SNR \(String(format: "%.1f", snrSummary.min))-\(String(format: "%.1f", snrSummary.max)) dB (avg \(String(format: "%.1f", snrSummary.avg))), RSSI \(rssiSummary.min)-\(rssiSummary.max) dBm (avg \(Int(rssiSummary.avg))), from \(snrSamples.count) received packets with reported values"
        } else {
            "- No received-packet signal quality data in the retained log (either no packets received, or firmware didn't report SNR/RSSI on them)"
        }

        let text = """
        Retained mesh-log summary:
        - Entries sampled (up to the last 250 per log file): \(lines.count)
        - Radio events: \(radioEvents)
        - Telemetry events: \(telemetry)
        - Reconnect events: \(reconnects)
        - Connection/disconnect errors: \(connectionErrors)
        - Packet parse failures: \(parseErrors)
        - Send failures: \(sendErrors)
        - Other errors: \(otherErrors)
        \(signalLine)
        Recent entries:
        \(lines.suffix(80).joined(separator: "\n"))
        """

        return Evidence(
            text: text, lineCount: lines.count, radioEvents: radioEvents, telemetry: telemetry,
            connectionErrors: connectionErrors, parseErrors: parseErrors, sendErrors: sendErrors,
            otherErrors: otherErrors, reconnects: reconnects, snrSamples: snrSamples, rssiSamples: rssiSamples
        )
    }

    /// Pulls the value out of a `key=value` token in a space-separated log
    /// line (e.g. `snr=4.5` out of `... snr=4.5 rssi=-92 ...`) — `nil` for
    /// the `-` placeholder `formattedLogLine` writes when a firmware event
    /// didn't report that field, not just a missing token.
    static func token(_ key: String, in line: String) -> String? {
        guard let range = line.range(of: key) else { return nil }
        let rest = line[range.upperBound...]
        let value = rest.prefix { $0 != " " }
        return value == "-" ? nil : String(value)
    }

    static func summarize(_ values: [Double]) -> (min: Double, max: Double, avg: Double)? {
        guard !values.isEmpty else { return nil }
        return (values.min()!, values.max()!, values.reduce(0, +) / Double(values.count))
    }

    static func summarize(_ values: [Int]) -> (min: Int, max: Int, avg: Double)? {
        guard !values.isEmpty else { return nil }
        return (values.min()!, values.max()!, Double(values.reduce(0, +)) / Double(values.count))
    }

    private static func deterministicSummary(evidence: Evidence, snapshots: [DeviceWidgetSnapshot]) -> String {
        var sentences = [
            "A sample of the retained local history (the most recent entries of each log file) contains \(evidence.lineCount) entries, including \(evidence.radioEvents) radio events, \(evidence.telemetry) telemetry events, and \(evidence.reconnects) reconnect events."
        ]
        if evidence.totalErrors > 0 {
            sentences.append("\(evidence.totalErrors) errors: \(evidence.connectionErrors) connection, \(evidence.parseErrors) parse, \(evidence.sendErrors) send, \(evidence.otherErrors) other.")
        } else {
            sentences.append("No errors recorded.")
        }
        if let snr = summarize(evidence.snrSamples), let rssi = summarize(evidence.rssiSamples) {
            sentences.append("Received-packet signal quality from \(evidence.snrSamples.count) samples: SNR averaging \(String(format: "%.1f", snr.avg)) dB (range \(String(format: "%.1f", snr.min))-\(String(format: "%.1f", snr.max))), RSSI averaging \(Int(rssi.avg)) dBm (range \(rssi.min)-\(rssi.max)).")
        }
        if snapshots.isEmpty {
            sentences.append("No saved devices yet.")
        } else {
            let deviceLines = snapshots.map { snapshot in
                "\(snapshot.displayName): \(snapshot.isConnected ? "connected" : "not connected"), \(snapshot.unreadCount) unread, \(snapshot.contactCount) known contacts (\(snapshot.repeaterCount) repeaters)"
            }
            sentences.append("Devices — " + deviceLines.joined(separator: "; ") + ".")
        }
        return sentences.joined(separator: " ")
    }

    private func generateNarrative(
        from prompt: String, instructions: String, fallback: String
    ) async -> (report: String, status: String, usedModel: Bool) {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard model.isAvailable else {
                return (fallback, "Apple Intelligence is unavailable or disabled; showing local statistics.", false)
            }
            let session = LanguageModelSession(model: model, instructions: instructions)
            do {
                let response = try await session.respond(to: prompt)
                return (response.content, "Analyzed on device with Apple Intelligence.", true)
            } catch {
                return (fallback, "On-device analysis was unavailable; showing local statistics.", false)
            }
        }
        #endif
        return (fallback, "This device or OS version does not support Apple Intelligence analysis; showing local statistics.", false)
    }
}
