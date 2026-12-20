//
//  SavedRepeaterPasswordsView.swift
//  SwiftMesh
//
//  Settings > App Security > Saved Repeater & Room Passwords — a global
//  view of every "Remember password" entry RepeaterAdminService has saved
//  to the Keychain, across every device profile, with a per-node Forget.
//  Each repeater/room's own admin screen can already forget its own saved
//  password, but there was no single place to see or clear ALL of them —
//  matching mesh-client's "Saved passwords" sidebar section.
//

import SwiftUI
import SwiftData

struct SavedRepeaterPasswordsView: View {
    @Query private var contacts: [PersistedContact]
    @State private var rememberedHexes: [String] = []

    /// The query spans every device profile, and the same repeater is one
    /// row per profile that knows it, so keys repeat by design; uniqueKeys
    /// would trap for anyone with two companions sharing a repeater.
    private var contactsByPublicKey: [String: PersistedContact] {
        Dictionary(contacts.map { ($0.publicKeyHex, $0) }, uniquingKeysWith: { a, b in
            a.lastModified >= b.lastModified ? a : b
        })
    }

    var body: some View {
        Form {
            if rememberedHexes.isEmpty {
                Text("No saved passwords yet. Turn on \"Save password\" when logging into a repeater or room to remember it here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(rememberedHexes, id: \.self) { hex in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(contactsByPublicKey[hex]?.advertisedName ?? "Unknown node")
                                Text(hex).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button("Forget", role: .destructive) {
                                forget(hex)
                            }
                        }
                    }
                } footer: {
                    Text("Forgetting a password here only removes the saved copy on this device — it does not log out or change anything on the node itself.")
                        .font(.caption2)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Saved Passwords")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear { refresh() }
    }

    private func refresh() {
        rememberedHexes = RepeaterAdminService.rememberedPublicKeyHexes.sorted()
    }

    private func forget(_ hex: String) {
        RepeaterAdminService.forgetSavedPassword(publicKeyHex: hex)
        refresh()
    }
}
