//
//  RepeaterCLIConsoleView.swift
//  SwiftMesh
//
//  A dedicated, full-screen terminal-style console for a logged-in
//  repeater/room server. Used to live as a "CLI Console" Form section
//  inside RepeaterAdminView, with a ScrollViewReader wrapping the *entire*
//  admin Form to jump to it on every new line — meaning the whole screen
//  yanked down to the console any time a reply arrived, even if you were
//  looking at Radio Settings or Telemetry. This is its own scroll region
//  with the input pinned to the bottom and nothing else on screen to jump
//  away from, closer to an actual terminal.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct RepeaterCLIConsoleView: View {
    /// Which kind of node this console talks to. A repeater/room takes
    /// commands through its admin login; another companion (v1.18+) takes
    /// them as `TXT_TYPE_CLI_COMMAND` and only if it granted Remote CLI.
    enum Mode { case repeater, companion }

    let services: DeviceServices
    let contact: PersistedContact
    var mode: Mode = .repeater
    @Environment(\.dismiss) private var dismiss

    @State private var commandText = ""
    @FocusState private var inputFocused: Bool
    private let actionToast = ActionToastCenter.shared

    private struct Line: Identifiable {
        let id: UUID
        let text: String
        let isOutgoing: Bool
    }

    private var lines: [Line] {
        switch mode {
        case .repeater:
            services.repeaterAdmin.commandLog.map { Line(id: $0.id, text: $0.text, isOutgoing: $0.isOutgoing) }
        case .companion:
            services.remoteCLI.commandLog.map { Line(id: $0.id, text: $0.text, isOutgoing: $0.isOutgoing) }
        }
    }

    private var commandChoices: [RepeaterAdminService.CommandReference] {
        switch mode {
        case .repeater: RepeaterAdminService.commandReference
        case .companion: RepeaterAdminService.companionCommandReference
        }
    }

    private var recentCommands: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for entry in lines.reversed() where entry.isOutgoing {
            if seen.insert(entry.text).inserted { ordered.append(entry.text) }
            if ordered.count == 8 { break }
        }
        return ordered
    }

    /// Live completion, same as the local-node console: tappable chips for
    /// known commands that match what's typed so far.
    private var matchingCommands: [RepeaterAdminService.CommandReference] {
        guard !commandText.isEmpty else { return [] }
        return commandChoices.filter {
            $0.usage.localizedCaseInsensitiveContains(commandText) || $0.insertionText.hasPrefix(commandText)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(lines) { entry in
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
                            if lines.isEmpty {
                                Text("Connected. Type a command below.")
                                    .font(.system(.footnote, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background(Color.black)
                    .onChange(of: lines.count) { _, _ in
                        if let last = lines.last {
                            withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                    .onAppear {
                        if let last = lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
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
            .navigationTitle("\(contact.advertisedName) Console")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .task {
                inputFocused = true
                if mode == .companion { services.remoteCLI.beginSession(with: contact) }
            }
            .onDisappear {
                if mode == .companion { services.remoteCLI.endSession() }
            }
        }
    }

    private func send() {
        let text = commandText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        commandText = ""
        // Keep the prompt focused like a real terminal — onSubmit drops
        // focus on iOS, forcing a tap before every subsequent command.
        inputFocused = true
        Task {
            switch mode {
            case .repeater: await services.repeaterAdmin.sendCommand(text, to: contact)
            case .companion: await services.remoteCLI.sendCommand(text, to: contact)
            }
        }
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
