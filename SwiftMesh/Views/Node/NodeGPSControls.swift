//
//  NodeGPSControls.swift
//  SwiftMesh
//
//  GPS receiver controls for the connected companion and for a logged-in
//  repeater, room or sensor: the v1.19 GPS commands are the same on both
//  (CommonGpsPrefs.cpp), only the way a command reaches the node differs.
//  Every change is read back from the node and shown as stored.
//

import SwiftUI

@MainActor
@Observable
final class NodeGPSControls {
    /// Sends one CLI command and returns the node's reply (nil: no reply).
    typealias Runner = @MainActor (String) async -> String?

    private let run: Runner
    /// `gps setloc` exists on repeaters, rooms and sensors only.
    let supportsSetLocation: Bool

    private(set) var status: String?
    private(set) var periodSeconds: Int?
    private(set) var fix: String?
    private(set) var isUnsupported = false
    private(set) var lastResult: String?
    private(set) var isWorking = false

    init(supportsSetLocation: Bool, run: @escaping Runner) {
        self.supportsSetLocation = supportsSetLocation
        self.run = run
    }

    func load() async {
        isWorking = true
        defer { isWorking = false }
        guard let reply = await run("gps") else {
            lastResult = String(localized: "The node didn't reply.")
            return
        }
        if NodeCLIReply.isError(reply) {
            isUnsupported = NodeCLIReply.isUnsupported(reply)
            status = nil
            if !isUnsupported { lastResult = reply }
            return
        }
        isUnsupported = false
        status = NodeCLIReply.value(reply) ?? reply
        if let period = await run("gps period") { periodSeconds = NodeCLIReply.gpsPeriodSeconds(period) }
        if let fixReply = await run("gps fix") { fix = NodeCLIReply.value(fixReply) ?? fixReply }
    }

    func setEnabled(_ on: Bool) async { await perform(on ? "gps on" : "gps off") }
    func setPeriod(seconds: Int) async { await perform("gps period \(NodeCLIReply.durationArgument(seconds: seconds))") }
    func fixOnce(syncClock: Bool) async { await perform(syncClock ? "gps once -s" : "gps once") }
    func syncClock() async { await perform("gps sync") }
    func setLocationFromGPS() async { await perform("gps setloc") }

    /// Runs a command, shows its reply, then re-reads the GPS state.
    private func perform(_ command: String) async {
        isWorking = true
        let reply = await run(command)
        lastResult = reply ?? String(localized: "The node didn't reply.")
        isWorking = false
        await load()
    }
}

struct NodeGPSSection: View {
    @Bindable var gps: NodeGPSControls

    private static let periods: [(LocalizedStringResource, Int)] = [
        ("Continuous", 0), ("Every 15 Minutes", 900), ("Every Hour", 3_600),
        ("Every 6 Hours", 21_600), ("Every Day", 86_400),
    ]

    var body: some View {
        Section("GPS Receiver", symbol: "location.circle.fill", tint: .green) {
            if gps.isUnsupported {
                Text("This node has no GPS receiver, or its firmware is older than v1.19.")
                    .foregroundStyle(.secondary)
            } else if let status = gps.status {
                LabeledContent("Status", value: status)
                if let fix = gps.fix {
                    LabeledContent("Last Fix", value: fix)
                }
                Toggle("GPS On", isOn: Binding(
                    get: { status.lowercased().hasPrefix("on") },
                    set: { on in Task { await gps.setEnabled(on) } }
                ))
                Picker("Acquire", selection: Binding(
                    get: { gps.periodSeconds ?? 0 },
                    set: { seconds in Task { await gps.setPeriod(seconds: seconds) } }
                )) {
                    ForEach(Self.periods, id: \.1) { title, seconds in
                        Text(title).tag(seconds)
                    }
                    if let current = gps.periodSeconds, !Self.periods.contains(where: { $0.1 == current }) {
                        Text("Every \(NodeCLIReply.durationArgument(seconds: current))").tag(current)
                    }
                }
                Button("Get a Fix Now") { Task { await gps.fixOnce(syncClock: false) } }
                Button("Get a Fix and Set the Clock") { Task { await gps.fixOnce(syncClock: true) } }
                Button("Set the Clock From GPS") { Task { await gps.syncClock() } }
                if gps.supportsSetLocation {
                    Button("Use GPS Position as Saved Location") { Task { await gps.setLocationFromGPS() } }
                }
            } else {
                Button("Read GPS Settings") { Task { await gps.load() } }
            }
            if gps.isWorking {
                ProgressView()
            }
            if let result = gps.lastResult {
                Text(result)
                    .font(.caption)
                    .foregroundStyle(NodeCLIReply.isError(result) ? Color.accessibleError : .secondary)
            }
        }
        .disabled(gps.isWorking)
    }
}
