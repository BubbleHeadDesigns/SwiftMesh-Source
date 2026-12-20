import SwiftUI

/// Native controls for the Wi-Fi settings introduced by MeshCore companion
/// firmware v1.18. Commands still go through the companion CLI so this view
/// remains compatible with board-specific firmware extensions.
struct CompanionWiFiSettingsView: View {
    let cli: LocalNodeCLIService
    let nodeName: String

    @Environment(\.dismiss) private var dismiss
    @State private var ssid = ""
    @State private var password = ""
    @State private var enabled = false
    @State private var status = "Not loaded"
    @State private var isLoading = false
    @State private var feedback: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Enable Wi-Fi", isOn: $enabled)
                        .disabled(isLoading)
                    TextField("Network name", text: $ssid)
                        .disabled(isLoading)
                    SecureField("New Wi-Fi password", text: $password)
                        .disabled(isLoading)
                    LabeledContent {
                        Text(status)
                    } label: {
                        Text("Status")
                    }
                        .font(.callout)
                } header: {
                    Text("Companion Wi-Fi")
                } footer: {
                    Text("Wi-Fi credentials are stored by the companion. The password is never read back into this screen.")
                }

                Section {
                    Button("Refresh") { Task { await load() } }
                        .disabled(isLoading)
                    Button("Save Wi-Fi Settings") { Task { await save() } }
                        .disabled(isLoading || ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let feedback {
                    Section("Result") {
                        Text(feedback)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("Companion Wi-Fi")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        let statusReply = await cli.runCommand("get wifi.status")
        status = clean(statusReply)
        let enabledReply = await cli.runCommand("get wifi.enabled")
        enabled = isOn(enabledReply)
        let ssidReply = await cli.runCommand("get wifi.ssid")
        if !clean(ssidReply).isEmpty, !clean(ssidReply).hasPrefix("Unknown") {
            ssid = clean(ssidReply)
        }
        feedback = "Loaded settings for \(nodeName)."
    }

    private func save() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        let trimmedSSID = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        let enabledReply = await cli.runCommand("set wifi.enabled \(enabled ? "on" : "off")")
        let ssidReply = await cli.runCommand("set wifi.ssid \(trimmedSSID)")
        var replies = [clean(enabledReply), clean(ssidReply)]
        if !password.isEmpty {
            replies.append(clean(await cli.runCommand("set wifi.pwd \(password)")))
            password = ""
        }
        status = clean(await cli.runCommand("get wifi.status"))
        feedback = replies.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func clean(_ reply: String) -> String {
        let value = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.hasPrefix("> ") ? String(value.dropFirst(2)) : value
    }

    private func isOn(_ reply: String) -> Bool {
        let value = clean(reply).lowercased()
        return value == "1" || value == "on" || value.contains("enabled=true") || value.contains("enabled: on")
    }
}
