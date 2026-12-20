//
//  SendMECPReportView.swift
//  SwiftMesh
//
//  Composes an MECP emergency report (see MECPReport) to send as plain
//  chat/DM text — the siren button in ChatComposer, gated by Settings >
//  MECP > "Show MECP Button in Chat".
//

import SwiftUI

struct SendMECPReportView: View {
    /// The byte budget the composer will enforce for this conversation.
    let maxBytes: Int
    /// Returns whether the report was actually queued. On failure the sheet
    /// stays open with an error instead of closing as if it had been sent.
    let onSend: (MECPReport) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var severity: MECPSeverity = .routine
    /// A short, honestly-labeled starting set (see MECPCode) rather than a
    /// full code catalog SwiftMesh doesn't actually have documented. Any
    /// other code can still be typed into customCode below.
    private static let quickCodes = ["M01", "M07", "D01"]
    @State private var selectedCodes: Set<String> = []
    @State private var customCode = ""
    @State private var freetext = ""
    @State private var sendError: String?

    /// A code is one letter and two digits; the same rule the parser uses,
    /// so anything else would go out as plain text no receiver treats as a
    /// report.
    private static func isValidCode(_ token: String) -> Bool {
        token.count == 3 && token.allSatisfy(\.isASCII) && token.first?.isLetter == true && token.dropFirst().allSatisfy(\.isNumber)
    }

    private var customTokens: [String] {
        customCode.uppercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private var invalidCustomTokens: [String] { customTokens.filter { !Self.isValidCode($0) } }

    private var allCodes: [String] {
        Self.quickCodes.filter(selectedCodes.contains) + customTokens.filter { Self.isValidCode($0) && !selectedCodes.contains($0) }
    }

    /// Free text whose first word looks like a code would be parsed as a
    /// code by every receiver.
    private var freetextStartsWithCode: Bool {
        guard let first = freetext.split(whereSeparator: \.isWhitespace).first else { return false }
        return Self.isValidCode(String(first).uppercased())
    }

    private var report: MECPReport {
        MECPReport(severity: severity, codes: allCodes, freetext: freetext.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var byteCount: Int { MeshMessageLimits.byteCount(for: report.encoded) }

    private var canSend: Bool {
        !allCodes.isEmpty && invalidCustomTokens.isEmpty && !freetextStartsWithCode && byteCount <= maxBytes
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Severity") {
                    Picker("Severity", selection: $severity) {
                        ForEach(MECPSeverity.allCases, id: \.self) { severity in
                            Text(severity.label).tag(severity)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(severityDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Codes") {
                    ForEach(Self.quickCodes, id: \.self) { code in
                        Button {
                            if selectedCodes.contains(code) { selectedCodes.remove(code) } else { selectedCodes.insert(code) }
                        } label: {
                            HStack {
                                Text("\(code): \(MECPCode.label(for: code) ?? code)")
                                Spacer()
                                if selectedCodes.contains(code) {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    TextField("Other codes (e.g. M12 B01)", text: $customCode)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.characters)
                        #endif
                    if !invalidCustomTokens.isEmpty {
                        Text("Not a valid code: \(invalidCustomTokens.joined(separator: ", ")). A code is one letter followed by two digits.")
                            .font(.caption).foregroundStyle(Color.accessibleError)
                    }
                }
                Section("Details") {
                    TextField("Free text (optional)", text: $freetext, axis: .vertical)
                        .lineLimit(1...4)
                    if freetextStartsWithCode {
                        Text("Free text can't start with a code-shaped word; receivers would read it as a code. Add a word in front of it.")
                            .font(.caption).foregroundStyle(Color.accessibleError)
                    }
                    Text("\(byteCount)/\(maxBytes) bytes")
                        .font(.caption2).monospacedDigit()
                        .foregroundStyle(byteCount > maxBytes ? Color.accessibleError : Color.secondary)
                }
                if let sendError {
                    Section {
                        Text(sendError).font(.caption).foregroundStyle(Color.accessibleError)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("MECP Emergency Report")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        if onSend(report) {
                            dismiss()
                        } else {
                            sendError = "Not sent. Check that the device is connected and that you can post in this conversation, then try again."
                        }
                    }
                    .disabled(!canSend)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 440)
        #endif
    }

    private var severityDescription: String {
        switch severity {
        case .mayday: "Life-threatening emergency. Alerts everyone who hears it, even in a muted conversation."
        case .urgent: "Serious but not immediately life-threatening. Also bypasses mute."
        case .safety: "A safety concern worth flagging, not an emergency."
        case .routine: "Routine report: status, an acknowledgement, or a drill."
        }
    }
}
