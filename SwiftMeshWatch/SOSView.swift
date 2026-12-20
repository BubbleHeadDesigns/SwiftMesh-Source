//
//  SOSView.swift
//  SwiftMeshWatch
//
//  Sends an MECP emergency report (see MECPReport) from the wrist: pick
//  the severity and a code, choose where it goes, and hold the button to
//  send. Holding rather than tapping keeps a bumped wrist from sending a
//  MAYDAY. The watch's position goes in the free text when it has one.
//

import SwiftUI
import WatchKit

struct SOSView: View {
    @Environment(WatchConnectivityClient.self) private var client
    @Environment(WatchLocation.self) private var location
    @State private var severity: MECPSeverity = .mayday
    @State private var code = "M01"
    @State private var includeLocation = true
    @State private var destinationKey: String?
    @State private var isSending = false
    @State private var result: String?
    @State private var resultIsError = false

    /// The same starting set as the phone's report sheet.
    private static let codes = ["M01", "M07", "B03", "D01"]
    /// The firmware's text limit; the channel sender prefix comes off the
    /// phone's side, so keep well inside it.
    private static let maxBytes = 140

    private var destinations: [WatchChatSummary] {
        // Channels first: an emergency usually goes to everyone in range.
        client.chats.sorted { ($0.isChannel == true ? 0 : 1, $0.title) < ($1.isChannel == true ? 0 : 1, $1.title) }
    }

    private var destination: WatchChatSummary? {
        destinations.first { $0.threadKey == destinationKey }
    }

    private var report: MECPReport {
        var freetext = ""
        if includeLocation, let fix = location.reportCoordinate {
            freetext = String(format: "%.5f,%.5f", fix.latitude, fix.longitude)
        }
        return MECPReport(severity: severity, codes: [code], freetext: freetext)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Severity", selection: $severity) {
                    ForEach(MECPSeverity.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("Code", selection: $code) {
                    ForEach(Self.codes, id: \.self) { code in
                        Text("\(code) \(MECPCode.label(for: code) ?? "")").tag(code)
                    }
                }
                if destinations.isEmpty {
                    Text("No conversations yet. Open SwiftMesh on your iPhone first.")
                        .font(.caption2).foregroundStyle(.secondary)
                } else {
                    Picker("Send To", selection: Binding(
                        get: { destination?.threadKey ?? "" },
                        set: { destinationKey = $0 }
                    )) {
                        Text("Choose a conversation").tag("")
                        ForEach(destinations) { Text($0.title).tag($0.threadKey) }
                    }
                }
                Toggle("Include My Location", isOn: $includeLocation)
                if includeLocation, location.reportCoordinate == nil {
                    Text(location.isDenied ? "Location is off for SwiftMesh." : "No recent accurate fix. Report will omit location.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if !client.isPhoneReachable {
                    Text("iPhone unreachable. SOS reports cannot be queued.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Section {
                    holdToSend
                    Text(report.encoded).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    if let result {
                        Text(result).font(.caption2).foregroundStyle(resultIsError ? .red : .green)
                    }
                }
            }
            .disabled(isSending)
            .navigationTitle("SOS")
        }
        .onAppear { location.start() }
        .onDisappear { location.stop() }
    }

    private var holdToSend: some View {
        Label(isSending ? "Sending…" : "Hold to Send \(severity.label)", systemImage: "sos")
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(severity.bypassesMute ? Color.red : Color.orange, in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(.white)
            .onLongPressGesture(minimumDuration: 1.5) { send() }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Sends the report to \(destination?.title ?? "the selected conversation").")
            .accessibilityAction { send() }
            .disabled(isSending || destination == nil || !client.isPhoneReachable)
            .listRowBackground(Color.clear)
    }

    private func send() {
        guard client.isPhoneReachable, let destination, !isSending else { return }
        let text = report.encoded
        guard text.utf8.count <= Self.maxBytes else {
            result = String(localized: "Report too long to send.")
            resultIsError = true
            return
        }
        isSending = true
        result = nil
        Task {
            switch await client.sendReport(text: text, threadKey: destination.threadKey) {
            case .accepted:
                WKInterfaceDevice.current().play(.success)
                result = String(localized: "iPhone accepted report for \(destination.title).")
                resultIsError = false
            case .unconfirmed:
                WKInterfaceDevice.current().play(.notification)
                result = String(localized: "No confirmation. Check the chat before retrying.")
                resultIsError = true
            case .failed:
                WKInterfaceDevice.current().play(.failure)
                result = String(localized: "Not sent. Check the iPhone and radio connection.")
                resultIsError = true
            }
            isSending = false
        }
    }
}
