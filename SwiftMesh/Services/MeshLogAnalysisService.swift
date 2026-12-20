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

    /// Only numeric measurements and totals cross the diagnostics/model boundary.
    struct Evidence: Sendable {
        let capturedAt: Date
        let lineCount: Int
        let devices: String
        var radioEvents = 0
        var telemetry = 0
        var connectionErrors = 0
        var disconnects = 0
        var parseErrors = 0
        var sendErrors = 0
        var otherErrors = 0
        var reconnects = 0
        var snrSamples: [Double] = []
        var rssiSamples: [Int] = []
        var totalErrors: Int { connectionErrors + parseErrors + sendErrors + otherErrors }

        var signal: String {
            var result = ["Received packet entries: \(radioEvents)."]
            if snrSamples.count == 1, let value = snrSamples.first {
                result.append("One SNR reading of \(value) dB.")
            } else if let s = MeshLogAnalysisService.summarize(snrSamples) {
                result.append("SNR averaged \(String(format: "%.1f", s.avg)) dB across \(snrSamples.count) samples (\(s.min) to \(s.max) dB).")
            } else { result.append("No SNR readings.") }
            if rssiSamples.count == 1, let value = rssiSamples.first {
                result.append("One RSSI reading of \(value) dBm.")
            } else if let r = MeshLogAnalysisService.summarize(rssiSamples) {
                result.append("RSSI averaged \(String(format: "%.1f", r.avg)) dBm across \(rssiSamples.count) samples (\(r.min) to \(r.max) dBm).")
            } else { result.append("No RSSI readings.") }
            return result.joined(separator: " ")
        }

        var connections: String {
            "Reconnect attempts: \(reconnects). Disconnect events: \(disconnects). Connection failures: \(connectionErrors)."
        }

        var errors: String {
            "Recorded errors: \(totalErrors) (\(connectionErrors) connection, \(parseErrors) parse, \(sendErrors) send, \(otherErrors) other)."
        }

        var text: String {
            ["Sampled entries: \(lineCount) (up to 250 per log file). Telemetry entries: \(telemetry).",
             devices, signal, connections, errors].joined(separator: "\n")
        }
    }

    func analyze() async -> MeshLogAnalysis {
        guard Self.isEnabled else { return Self.disabledAnalysis() }

        let snapshots = LiveStatusSnapshots.current()
        let evidence = Self.evidence(lines: PersistentLogStore.loadAllKnownLogLines(), snapshots: snapshots)
        let deviceCount = snapshots.count
        let connectedDeviceCount = snapshots.filter(\.isConnected).count
        let totalUnread = snapshots.reduce(0) { $0 + $1.unreadCount }
        let totalContacts = snapshots.reduce(0) { $0 + $1.contactCount }
        let totalRepeaters = snapshots.reduce(0) { $0 + $1.repeaterCount }

        let deterministic = evidence.text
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
        let snapshots = LiveStatusSnapshots.current()
        let evidence = Self.evidence(lines: PersistentLogStore.loadAllKnownLogLines(), snapshots: snapshots)
        let deterministic = evidence.text
        let instructions = "You answer a SwiftMesh user's question about their own MeshCore mesh-radio diagnostics. Use only the supplied evidence; if it doesn't answer the question, say so plainly rather than guessing. Do not infer repeater delivery where none is observed. Answer in one or two sentences, suitable to be read aloud."
        let prompt = "Evidence:\n\(evidence.text)\n\nQuestion: \(trimmed)"
        let generated = await generateNarrative(from: prompt, instructions: instructions, fallback: deterministic)
        guard generated.usedModel else {
            return "Answering open-ended questions needs Apple Intelligence, which isn't available right now. Here's what's on record instead: \(deterministic)"
        }
        return generated.report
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

    private struct RepeaterEntry: Decodable {
        let level: String
        let text: String
    }

    static func capture() -> Evidence {
        evidence(lines: PersistentLogStore.loadAllKnownLogLines(), snapshots: LiveStatusSnapshots.current())
    }

    static func evidence(lines: [String], snapshots: [DeviceWidgetSnapshot]) -> Evidence {
        let connected = snapshots.filter(\.isConnected).count
        let contacts = snapshots.reduce(0) { $0 + $1.contactCount }
        let repeaters = snapshots.reduce(0) { $0 + $1.repeaterCount }
        let unread = snapshots.reduce(0) { $0 + $1.unreadCount }
        let devices = "Device snapshots: \(snapshots.count), \(connected) connected. Across profiles: \(contacts) contacts including \(repeaters) repeaters, \(unread) unread messages."
        var result = Evidence(capturedAt: .now, lineCount: lines.count, devices: devices)
        let decoder = JSONDecoder()
        for line in lines {
            let event: String
            if line.hasPrefix("{") {
                // A CLI reply can contain arbitrary text, including apparent event fields.
                guard let entry = try? decoder.decode(RepeaterEntry.self, from: Data(line.utf8)) else { continue }
                event = entry.level.lowercased()
                if (event == "status" || event == "telemetry") && entry.text.hasPrefix("\(event) request failed:") {
                    result.otherErrors += 1
                    continue
                }
            } else if line.hasPrefix("rx ") || line.contains(" rx ") {
                result.radioEvents += 1
                if let value = token("snr=", in: line).flatMap(Double.init), (-128...127).contains(value) {
                    result.snrSamples.append(value)
                }
                if let value = token("rssi=", in: line).flatMap(Int8.init) {
                    result.rssiSamples.append(Int(value))
                }
                continue
            } else {
                guard let name = token("event=", in: line) else { continue }
                event = name.lowercased()
                if event == "connectionstatechanged" {
                    switch token("state=", in: line) {
                    case "reconnecting": result.reconnects += 1
                    case "disconnected": result.disconnects += 1
                    case "failed": result.connectionErrors += 1
                    default: break
                    }
                    continue
                }
            }
            switch event {
            case "telemetryresponse": result.telemetry += 1
            case "parsefailure": result.parseErrors += 1
            case "sendfailed", "senderror": result.sendErrors += 1
            case "error", "loginfailed": result.otherErrors += 1
            default: break
            }
        }
        return result
    }

    /// Pulls the value out of a `key=value` token in a space-separated log
    /// line (e.g. `snr=4.5` out of `... snr=4.5 rssi=-92 ...`) — `nil` for
    /// the `-` placeholder `formattedLogLine` writes when a firmware event
    /// didn't report that field, not just a missing token.
    static func token(_ key: String, in line: String) -> String? {
        guard let field = line.split(whereSeparator: { $0.isWhitespace }).first(where: { $0.hasPrefix(key) }) else { return nil }
        let value = field.dropFirst(key.count)
        return value.isEmpty || value == "-" ? nil : String(value)
    }

    static func summarize(_ values: [Double]) -> (min: Double, max: Double, avg: Double)? {
        guard !values.isEmpty else { return nil }
        return (values.min()!, values.max()!, values.reduce(0, +) / Double(values.count))
    }

    static func summarize(_ values: [Int]) -> (min: Int, max: Int, avg: Double)? {
        guard !values.isEmpty else { return nil }
        return (values.min()!, values.max()!, Double(values.reduce(0, +)) / Double(values.count))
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

/// A single chat owns this actor. Reset replaces it, including its model context.
actor MeshAnalyzerConversation {
    typealias Evidence = MeshLogAnalysisService.Evidence
    enum Topic: String, CaseIterable, Sendable {
        case signal = "Signal quality"
        case connections = "Reconnects"
        case errors = "Errors"

        var question: String {
            switch self {
            case .signal: "What do my signal readings show?"
            case .connections: "How often did my radios reconnect or disconnect?"
            case .errors: "What errors were recorded?"
            }
        }
        func facts(_ evidence: Evidence) -> String {
            switch self {
            case .signal: evidence.signal
            case .connections: evidence.connections
            case .errors: evidence.errors
            }
        }
    }

    struct Reply: Sendable {
        let evidence: Evidence
        let text: String
        let usedModel: Bool
    }

    private let enabled: @Sendable () -> Bool
    private let load: @Sendable () -> Evidence
    private let useModel: Bool
    private var snapshot: Evidence?
    private var busy = false
    // Foundation Models is unavailable on the minimum deployment targets.
    private var sessionBox: Any?

    init(enabled: @escaping @Sendable () -> Bool = { MeshLogAnalysisService.isEnabled },
         load: @escaping @Sendable () -> Evidence = { MeshLogAnalysisService.capture() },
         useModel: Bool = true) {
        self.enabled = enabled
        self.load = load
        self.useModel = useModel
    }

    func reply(to question: String, topic: Topic? = nil) async -> Reply? {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !Task.isCancelled, enabled(), !text.isEmpty else { return nil }
        busy = true
        defer { busy = false }
        let evidence = snapshot ?? load()
        snapshot = evidence
        guard !Task.isCancelled, enabled() else { return nil }
        let fallback = topic?.facts(evidence) ?? evidence.text
        let answer = useModel ? await generate(text, evidence: evidence) : nil
        guard !Task.isCancelled, enabled() else { return nil }
        return Reply(evidence: evidence, text: answer ?? fallback, usedModel: answer != nil)
    }

    private func generate(_ question: String, evidence: Evidence) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard model.isAvailable else { return nil }
            let session: LanguageModelSession
            if let existing = sessionBox as? LanguageModelSession {
                session = existing
            } else {
                let instructions = """
                Answer questions about SwiftMesh using only this fixed diagnostic sample.
                Counts may include the same contact on several radios. Disconnects can be intentional.
                Reconnect attempts do not confirm success. No delivery, cause, time range or trend can
                be inferred from these totals. Say when evidence is missing. Keep answers brief.
                \(evidence.text)
                """
                session = LanguageModelSession(model: model, instructions: instructions)
                sessionBox = session
            }
            do {
                let response = try await session.respond(to: question)
                let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            } catch {
                sessionBox = nil
            }
        }
        #endif
        return nil
    }
}
