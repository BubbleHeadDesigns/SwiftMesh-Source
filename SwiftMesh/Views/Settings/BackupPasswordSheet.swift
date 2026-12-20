import SwiftUI
import SwiftData

struct BackupPasswordSheet: View {
    let encryptedFile: Data?
    let completion: (Data) throws -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirmation = ""
    @State private var working = false
    @State private var failure: String?

    private var exporting: Bool { encryptedFile == nil }
    private var ready: Bool {
        exporting ? password.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12
            && password == confirmation : !password.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Backup password", text: $password)
                    if exporting {
                        SecureField("Confirm password", text: $confirmation)
                    }
                        if !confirmation.isEmpty && confirmation != password {
                            Text("Passwords do not match.").foregroundStyle(Color.accessibleError)
                        }
                } footer: {
                    if exporting {
                        Text("Use at least 12 characters. Save the password separately. SwiftMesh cannot recover it.")
                    } else {
                        Text("Enter the password used when this backup was exported.")
                    }
                }
                if let failure { Text(failure).foregroundStyle(Color.accessibleError) }
                if working { ProgressView() }
            }
            .formStyle(.grouped)
            .disabled(working)
            .navigationTitle(exporting ? "Encrypt Backup" : "Unlock Backup")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(working)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue", action: process).disabled(!ready || working)
                }
            }
        }
        .interactiveDismissDisabled(working)
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 320)
        #endif
    }

    private func process() {
        guard ready, !working else { return }
        working = true
        failure = nil
        Task {
            defer { working = false }
            do {
                let input = try encryptedFile ?? AppBackupService.makeDocument(from: context).data
                let output = try await Task.detached(priority: .userInitiated) { [password, exporting] in
                    try exporting ? BackupEnvelope.seal(input, password: password)
                                  : BackupEnvelope.open(input, password: password)
                }.value
                try completion(output)
                password = ""
                confirmation = ""
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
