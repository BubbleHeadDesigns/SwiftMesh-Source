//
//  MessageAutomationsView.swift
//  SwiftMesh
//
//  Settings › Message Automations. See MessageAutomation.swift for how
//  rules are matched and run.
//

import SwiftUI

struct MessageAutomationsView: View {
    @State private var rules: [MessageAutomationRule] = MessageAutomationStore.rules()
    @State private var editing: MessageAutomationRule?

    var body: some View {
        List {
            Section {
                Button {
                    editing = MessageAutomationRule(name: "")
                } label: {
                    Label("New Automation", systemImage: "plus.circle.fill")
                }
            } footer: {
                Text("Act when a message arrives: from a certain node, in a certain channel or conversation, or containing a word. An automation can alert you, even in a muted conversation, and run a shortcut with the message text as its input.")
            }
            Section("Automations") {
                if rules.isEmpty {
                    Text("No automations yet.").foregroundStyle(.secondary)
                }
                ForEach($rules) { $rule in
                    Button { editing = rule } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.name).foregroundStyle(.primary)
                                Text(Self.summary(rule))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("Enabled", isOn: $rule.isEnabled)
                                .labelsHidden()
                                .onChange(of: rule.isEnabled) { _, _ in save() }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    rules.remove(atOffsets: offsets)
                    save()
                }
            }
            #if os(iOS)
            Section {
                Text("iOS only lets SwiftMesh start a shortcut while it's open. When it's in the background, the alert offers to run the shortcut instead: tap it, or choose Run Shortcut.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            #endif
        }
        .navigationTitle("Message Automations")
        .sheet(item: $editing) { rule in
            MessageAutomationEditor(rule: rule) { saved in
                if let index = rules.firstIndex(where: { $0.id == saved.id }) {
                    rules[index] = saved
                } else {
                    rules.append(saved)
                }
                save()
            } onDelete: { deleted in
                rules.removeAll { $0.id == deleted.id }
                save()
            }
        }
    }

    private func save() {
        MessageAutomationStore.setRules(rules)
    }

    /// "From Summit · in #weather · then alert and run Log It".
    static func summary(_ rule: MessageAutomationRule) -> String {
        var parts: [String] = []
        let from = rule.fromName.trimmingCharacters(in: .whitespacesAndNewlines)
        parts.append(from.isEmpty
            ? String(localized: "From anyone")
            : rule.fromMatch == .contains
                ? String(localized: "From a name containing “\(from)”")
                : String(localized: "From \(from)"))
        parts.append(rule.conversation.map { String(localized: "in \($0.name)") } ?? String(localized: "anywhere"))
        let keyword = rule.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !keyword.isEmpty { parts.append(String(localized: "containing “\(keyword)”")) }
        var actions: [String] = []
        if rule.alert { actions.append(String(localized: "alert")) }
        if rule.runsShortcut { actions.append(String(localized: "run \(rule.shortcutName)")) }
        parts.append(actions.isEmpty
            ? String(localized: "does nothing")
            : String(localized: "then \(actions.formatted(.list(type: .and)))"))
        return parts.joined(separator: " · ")
    }
}

private struct MessageAutomationEditor: View {
    @State var rule: MessageAutomationRule
    let onSave: (MessageAutomationRule) -> Void
    let onDelete: (MessageAutomationRule) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isNew: Bool

    /// Channels and contacts across your radios, as Shortcuts sees them.
    private let conversations: [MeshConversationEntity] =
        MeshDirectoryStore.loadChannels().map(MeshConversationEntity.init(channel:))
            + MeshDirectoryStore.loadContacts().map(MeshConversationEntity.init(contact:))

    init(
        rule: MessageAutomationRule,
        onSave: @escaping (MessageAutomationRule) -> Void,
        onDelete: @escaping (MessageAutomationRule) -> Void
    ) {
        _rule = State(initialValue: rule)
        _isNew = State(initialValue: rule.name.isEmpty)
        self.onSave = onSave
        self.onDelete = onDelete
    }

    private var conversationSelection: Binding<String> {
        Binding(
            get: {
                guard let current = rule.conversation else { return "" }
                return conversations.first { $0.profileID == current.profileID && $0.threadID == current.threadID }?.id ?? ""
            },
            set: { id in
                rule.conversation = conversations.first { $0.id == id }.map {
                    MessageAutomationRule.Conversation(profileID: $0.profileID, threadID: $0.threadID, name: $0.name)
                }
            }
        )
    }

    private var canSave: Bool {
        !rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (rule.alert || rule.runsShortcut)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $rule.name, prompt: Text("e.g. Summit on #weather"))
                    Toggle("Enabled", isOn: $rule.isEnabled)
                }
                Section {
                    Picker("From", selection: $rule.fromMatch) {
                        Text("Name Is").tag(MessageAutomationRule.FromMatch.is)
                        Text("Name Contains").tag(MessageAutomationRule.FromMatch.contains)
                    }
                    TextField(rule.fromMatch == .is ? "Name" : "Part of Name", text: $rule.fromName, prompt: Text("Anyone"))
                        .autocorrectionDisabled()
                    Picker("In", selection: conversationSelection) {
                        Text("Any Conversation").tag("")
                        ForEach(conversations) { conversation in
                            Text(conversation.isChannel ? conversation.name : "\(conversation.name) (\(conversation.deviceDisplayName))")
                                .tag(conversation.id)
                        }
                    }
                    TextField("Containing", text: $rule.keyword, prompt: Text("Any text"))
                        .autocorrectionDisabled()
                } header: {
                    Text("When a Message Arrives")
                } footer: {
                    Text("From checks a contact's name, a room post's author, or the name a channel message starts with (\"Name: message\"), ignoring case. Name Contains matches part of it, so \"STS\" matches \"MeshCore-STS T096\". On a channel, that name is whatever the sender typed, so anyone could use it.")
                }
                Section {
                    Toggle("Alert Me", isOn: $rule.alert)
                    TextField("Run Shortcut", text: $rule.shortcutName, prompt: Text("Shortcut name"))
                        .autocorrectionDisabled()
                } header: {
                    Text("Then")
                } footer: {
                    Text("Alert Me notifies you even if the conversation is muted. Run Shortcut runs the shortcut with this exact name in the Shortcuts app, with the message text as its input.")
                }
                if !isNew {
                    Section {
                        Button("Delete Automation", role: .destructive) {
                            onDelete(rule)
                            dismiss()
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "New Automation" : "Edit Automation")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        rule.name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSave(rule)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 480)
        #endif
    }
}
