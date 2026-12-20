//
//  RepeaterNodeSettings.swift
//  SwiftMesh
//
//  Repeater, room server and sensor settings added in firmware v1.19,
//  through the remote CLI (needs an admin login): whether adverts carry a
//  location (`advert.loc`, which replaces `gps advert`) and the read-only
//  password (`ro.password`, repeaters and sensors), whose logins can read
//  status and telemetry and subscribe to telemetry push but change nothing.
//  Formats from the v1.19.0 source (CommonCLI.cpp). Each change is read
//  back from the node and shown as stored; the password itself is never
//  shown, only whether one is set.
//

import SwiftUI
import MeshCore

@MainActor
@Observable
final class RepeaterNodeSettings {
    typealias Runner = @MainActor (String) async -> String?

    private let run: Runner
    /// `ro.password` exists on repeaters and sensors, not room servers.
    let supportsReadOnlyPassword: Bool

    private(set) var advertLocation: AdvertLocationPolicy?
    private(set) var hasReadOnlyPassword: Bool?
    private(set) var hasLoaded = false
    private(set) var isWorking = false
    private(set) var lastResult: String?

    init(supportsReadOnlyPassword: Bool, run: @escaping Runner) {
        self.supportsReadOnlyPassword = supportsReadOnlyPassword
        self.run = run
    }

    func load() async {
        isWorking = true
        defer { isWorking = false; hasLoaded = true }
        advertLocation = await run("get advert.loc").flatMap(NodeCLIReply.value).flatMap(AdvertLocationPolicy.init(rawValue:))
        if supportsReadOnlyPassword, let reply = await run("get ro.password"), !NodeCLIReply.isError(reply) {
            hasReadOnlyPassword = !(NodeCLIReply.value(reply) ?? "").isEmpty
        } else {
            hasReadOnlyPassword = nil
        }
    }

    func setAdvertLocation(_ policy: AdvertLocationPolicy) async {
        await perform("set advert.loc \(policy.rawValue)")
    }

    /// Empty clears it, which turns read-only logins off.
    func setReadOnlyPassword(_ password: String) async {
        await perform(password.isEmpty ? "set ro.password" : "set ro.password \(password)")
    }

    private func perform(_ command: String) async {
        isWorking = true
        lastResult = await run(command) ?? String(localized: "The node didn't reply.")
        isWorking = false
        await load()
    }
}

struct RepeaterNodeSettingsSection: View {
    @Bindable var settings: RepeaterNodeSettings
    @State private var passwordDraft = ""

    var body: some View {
        Section {
            if !settings.hasLoaded {
                ProgressView()
            } else if settings.advertLocation == nil && settings.hasReadOnlyPassword == nil {
                Text("These settings need firmware v1.19 or later on this node.")
                    .foregroundStyle(.secondary)
            }
            if let policy = settings.advertLocation {
                Picker("Location in Adverts", selection: Binding(
                    get: { policy },
                    set: { value in Task { await settings.setAdvertLocation(value) } }
                )) {
                    ForEach(AdvertLocationPolicy.allCases) { Text($0.title).tag($0) }
                }
            }
            if let hasPassword = settings.hasReadOnlyPassword {
                LabeledContent("Read-Only Password", value: hasPassword ? String(localized: "Set") : String(localized: "Off"))
                HStack {
                    SecureField("New read-only password", text: $passwordDraft)
                    Button("Save") {
                        let password = passwordDraft
                        passwordDraft = ""
                        Task { await settings.setReadOnlyPassword(password) }
                    }
                    .disabled(passwordDraft.isEmpty)
                }
                if hasPassword {
                    Button("Turn Off Read-Only Logins", role: .destructive) {
                        Task { await settings.setReadOnlyPassword("") }
                    }
                }
            }
            if let result = settings.lastResult {
                Text(LocalNodeCLIService.redactedForLog(result))
                    .font(.caption)
                    .foregroundStyle(NodeCLIReply.isError(result) ? Color.accessibleError : .secondary)
            }
        } header: {
            SettingsSectionHeader(title: "Sharing & Access", symbol: "person.badge.shield.checkmark.fill", tint: .orange)
        } footer: {
            Text("A read-only login can see status and telemetry and subscribe to telemetry push, but can't change anything. It must differ from the admin and guest passwords, and isn't remembered after the node reboots.")
        }
        .disabled(settings.isWorking)
        .task { if !settings.hasLoaded { await settings.load() } }
    }
}
