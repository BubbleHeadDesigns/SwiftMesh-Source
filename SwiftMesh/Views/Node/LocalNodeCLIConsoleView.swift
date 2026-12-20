//
//  LocalNodeCLIConsoleView.swift
//  SwiftMesh
//
//  Terminal-style console for the directly connected node — same layout
//  as RepeaterCLIConsoleView, minus the login/role machinery that's
//  specific to a remote repeater's admin session.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct LocalNodeCLIConsoleView: View {
    let services: DeviceServices
    let nodeName: String
    @Environment(\.dismiss) private var dismiss

    @State private var commandText = ""
    @State private var showingCommandReference = false
    @FocusState private var inputFocused: Bool
    private let actionToast = ActionToastCenter.shared

    private var cli: LocalNodeCLIService { services.localNodeCLI }
    private var recentCommands: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for entry in cli.commandLog.reversed() where entry.isOutgoing {
            if seen.insert(entry.text).inserted { ordered.append(entry.text) }
            if ordered.count == 8 { break }
        }
        return ordered
    }
    /// Live autocomplete: matches the known command list against whatever's
    /// typed so far, same idea as a shell's tab-completion but shown as
    /// tappable chips since there's no physical Tab key. Only shown while
    /// actively typing — `recentCommands` below covers the empty-field case.
    private var matchingCommands: [LocalNodeCLIService.CommandReference] {
        guard !commandText.isEmpty else { return [] }
        return LocalNodeCLIService.commandReference.filter {
            $0.usage.localizedCaseInsensitiveContains(commandText) || $0.insertionText.hasPrefix(commandText)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(cli.commandLog) { entry in
                                HStack(alignment: .top, spacing: 6) {
                                    Text(entry.isOutgoing ? ">" : "<")
                                        .foregroundStyle(entry.isOutgoing ? .green : .cyan)
                                    Text(entry.text)
                                        .foregroundStyle(entry.isOutgoing ? .white : Color(white: 0.8))
                                        .textSelection(.enabled)
                                }
                                .font(.system(.footnote, design: .monospaced))
                                .id(entry.id)
                                .contextMenu {
                                    Button("Copy", systemImage: "doc.on.doc") { copyToClipboard(entry.text) }
                                }
                            }
                            if cli.commandLog.isEmpty {
                                Text("Connected. Type a command below.")
                                    .font(.system(.footnote, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background(Color.black)
                    .onChange(of: cli.commandLog.count) { _, _ in
                        if let last = cli.commandLog.last {
                            withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                    .onAppear {
                        if let last = cli.commandLog.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }

                if !commandText.isEmpty {
                    if !matchingCommands.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(matchingCommands) { reference in
                                    Button {
                                        commandText = reference.insertionText
                                    } label: {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(reference.usage).font(.caption.monospaced().bold())
                                            Text(reference.description).font(.caption2)
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 6)
                        }
                        .background(.ultraThinMaterial)
                    }
                } else if !recentCommands.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(recentCommands, id: \.self) { command in
                                Button(command) { commandText = command }
                                    .font(.caption.monospaced())
                                    .buttonStyle(.bordered)
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 6)
                    }
                    .background(.ultraThinMaterial)
                }

                Divider()

                HStack {
                    Text(">")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                    TextField("command", text: $commandText)
                        .font(.system(.body, design: .monospaced))
                        .textFieldStyle(.plain)
                        .focused($inputFocused)
                        #if os(iOS)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        #endif
                        .onSubmit(send)
                    Button("Send", action: send)
                        .disabled(commandText.isEmpty)
                }
                .padding(10)
            }
            .actionToastSurface()
            .navigationTitle("\(nodeName) Console")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Commands", systemImage: "questionmark.circle") { showingCommandReference = true }
                }
            }
            .sheet(isPresented: $showingCommandReference) {
                CommandReferenceView { selected in
                    commandText = selected
                    showingCommandReference = false
                    inputFocused = true
                }
            }
            .task { inputFocused = true }
        }
    }

    private func send() {
        let text = commandText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        commandText = ""
        // Keep the prompt focused like a real terminal — onSubmit drops
        // focus on iOS, forcing a tap before every subsequent command.
        inputFocused = true
        Task { await cli.runCommand(text) }
    }

    private func copyToClipboard(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
        actionToast.show("Copied to clipboard")
    }
}

/// Full command reference, reached from the console's toolbar — the
/// autocomplete row only ever shows matches for what's already typed, which
/// isn't discoverable for someone who doesn't know any command yet.
private struct CommandReferenceView: View {
    @Environment(\.dismiss) private var dismiss
    let onSelect: (String) -> Void

    var body: some View {
        NavigationStack {
            List(LocalNodeCLIService.commandReference) { reference in
                Button {
                    onSelect(reference.insertionText)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(reference.usage).font(.system(.body, design: .monospaced))
                        Text(reference.description).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .navigationTitle("Commands")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
    }
}
