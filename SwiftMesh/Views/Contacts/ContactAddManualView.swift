//
//  ContactAddManualView.swift
//  SwiftMesh
//
//  Adds a contact by its raw public key — for a node you know the key of
//  but that hasn't advertised yet (so it's not in the pending-approval
//  queue, see PendingContactsService) and you don't have a QR/URI for
//  (see ContactImportView). Goes through the same updateContact call the
//  package's own docs show for this exact case, with flood routing
//  (outPathLength 0xFF) since there's no known path to a node that's never
//  been heard from.
//

import SwiftUI
import MeshCore

struct ContactAddManualView: View {
    let connection: DeviceConnection
    let services: DeviceServices
    @Environment(\.dismiss) private var dismiss

    @State private var publicKeyHexText = ""
    @State private var name = ""
    @State private var type: ContactType = .chat
    @State private var statusText: String?
    @State private var isAdding = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Contact") {
                    TextField("Public key (64 hex chars)", text: $publicKeyHexText, axis: .vertical)
                        #if os(iOS)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        #endif
                    TextField("Name", text: $name)
                    Picker("Type", selection: $type) {
                        Text("Chat").tag(ContactType.chat)
                        Text("Repeater").tag(ContactType.repeater)
                        Text("Room Server").tag(ContactType.room)
                    }
                }
                Section {
                    Button(isAdding ? "Adding…" : "Add Contact") {
                        Task { await addContact() }
                    }
                    .disabled(!isValid || isAdding)
                }
                if let statusText {
                    Text(statusText).foregroundStyle(statusText.hasPrefix("Added") ? .green : .red)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add Contact")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        #if os(macOS)
        // See DeviceScannerView: a Form-rooted sheet with no explicit size
        // can render with ~zero height on macOS instead of sizing itself
        // sensibly. Applying the same defensive fix here.
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    private var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && Self.parsePublicKey(publicKeyHexText) != nil
    }

    /// A hex string that decodes but isn't exactly 32 bytes (the firmware's
    /// fixed public-key size) is a more common typo than garbage input
    /// entirely — dropping a character or pasting a truncated key still
    /// produces valid hex, so length has to be checked as strictly as
    /// decodability.
    nonisolated static func parsePublicKey(_ raw: String) -> Data? {
        guard let data = Data(hexString: raw.trimmingCharacters(in: .whitespacesAndNewlines)), data.count == 32 else {
            return nil
        }
        return data
    }

    private func addContact() async {
        guard let session = connection.currentSession else {
            statusText = "Not connected."
            return
        }
        guard let publicKey = Self.parsePublicKey(publicKeyHexText) else {
            statusText = "Public key must be exactly 64 hex characters."
            return
        }
        isAdding = true
        defer { isAdding = false }
        do {
            try await session.updateContact(
                publicKey: publicKey,
                type: type,
                flags: ContactFlags(rawValue: 0),
                outPathLength: 0xFF,
                outPath: Data(),
                advertisedName: name.trimmingCharacters(in: .whitespacesAndNewlines),
                lastAdvertisement: .now,
                latitude: 0,
                longitude: 0
            )
            await services.contacts.refreshAfterAdding(session: session, deviceProfileID: connection.profileID, publicKey: publicKey)
            statusText = "Added."
            dismiss()
        } catch {
            statusText = "Couldn't add contact: \(error.userMessage)"
        }
    }
}
