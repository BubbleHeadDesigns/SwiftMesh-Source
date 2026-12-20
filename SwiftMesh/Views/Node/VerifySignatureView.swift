//
//  VerifySignatureView.swift
//  SwiftMesh
//
//  Checks that a piece of text was signed by a particular node's identity
//  key. The signer is picked from contacts (their full advertised public
//  key) or pasted. See MessageSignature for why signatures travel next to
//  the text instead of inside a mesh message.
//

import SwiftUI
import SwiftData
import MeshCore

struct VerifySignatureView: View {
    @Environment(\.dismiss) private var dismiss
    @Query private var contacts: [PersistedContact]
    @State private var text: String
    @State private var signature = ""
    @State private var publicKey: String
    @State private var result: MessageSignature.Result?

    init(deviceProfileID: String, text: String = "", signerPublicKeyHex: String? = nil) {
        _text = State(initialValue: text)
        _publicKey = State(initialValue: signerPublicKeyHex ?? "")
        _contacts = Query(filter: #Predicate<PersistedContact> { $0.deviceProfileID == deviceProfileID }, sort: \.advertisedName)
    }

    private var signerName: String? {
        let key = publicKey.filter { !$0.isWhitespace }.lowercased()
        return contacts.first { $0.publicKeyHex.lowercased() == key }?.advertisedName
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Signed Text") {
                    TextField("Exact text that was signed", text: $text, axis: .vertical)
                        .lineLimit(2...6)
                }
                Section {
                    TextField("Signature (hex or base64)", text: $signature, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                } header: {
                    Text("Signature")
                }
                Section {
                    TextField("Signer's public key", text: $publicKey, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    Menu("Choose a Contact") {
                        ForEach(contacts) { contact in
                            Button(contact.advertisedName) { publicKey = contact.publicKeyHex }
                        }
                    }
                    .disabled(contacts.isEmpty)
                } header: {
                    Text("Signer")
                } footer: {
                    if let signerName {
                        Text("Key belongs to \(signerName).")
                    }
                }
                Section {
                    Button("Verify") {
                        result = MessageSignature.verify(text: text, signature: signature, publicKey: publicKey)
                    }
                    .disabled(text.isEmpty || signature.isEmpty || publicKey.isEmpty)
                    if let result {
                        resultLabel(result)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Verify Signature")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .onChange(of: text) { _, _ in result = nil }
            .onChange(of: signature) { _, _ in result = nil }
            .onChange(of: publicKey) { _, _ in result = nil }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }

    @ViewBuilder
    private func resultLabel(_ result: MessageSignature.Result) -> some View {
        switch result {
        case .valid:
            Label(signerName.map { "Valid — signed by \($0)'s key" } ?? "Valid — signed by this key", systemImage: "checkmark.seal.fill")
                .foregroundStyle(Color.accessibleSuccess)
        case .invalid:
            Label("Not valid — the text was changed, or a different key signed it", systemImage: "xmark.seal.fill")
                .foregroundStyle(Color.accessibleError)
        case .malformedSignature:
            Label("That isn't a 64-byte signature in hex or base64", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.accessibleWarning)
        case .malformedPublicKey:
            Label("That isn't a full 32-byte public key", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.accessibleWarning)
        }
    }
}
