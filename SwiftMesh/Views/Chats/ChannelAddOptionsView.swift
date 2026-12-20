//
//  ChannelAddOptionsView.swift
//  SwiftMesh
//
//  Replaces the old single free-text "Join or Create" field with the
//  categorized flow MeshCore One uses: creating a channel (a fresh random
//  secret, shared via the channel's QR code) is a meaningfully different
//  action from joining one
//  someone else already made (you need THEIR exact secret, not a new one),
//  and a hashtag channel is different again (anyone can join just by
//  knowing the name — no secret to exchange). Conflating all three into
//  one text field made it easy to end up on the wrong channel: typing a
//  name you thought was a hashtag join actually re-derives a fresh secret,
//  which only matches if MeshCore's own hashtag convention happens to
//  agree.
//
//  "Create Community" (MeshCore One's fifth option, a bundle of channels
//  shared as one QR) has no equivalent here — SwiftMesh has no concept of
//  a multi-channel bundle, so it's not offered rather than faked.
//

import SwiftUI
import CryptoKit
import MeshCore

struct ChannelAddOptionsView: View {
    /// Called with the chosen name and how to derive its secret; the
    /// caller (ChannelsManageView) owns the actual device write and local
    /// mirroring, same as before this view existed.
    let onSubmit: (String, ChannelSecret) -> Void
    @Environment(\.dismiss) private var dismiss

    private enum Route: Hashable {
        case createPrivate, joinPrivate, joinHashtag, scanQR
    }
    @State private var route: Route?

    /// 128 bits from the system CSPRNG, the full MeshCore channel-key size.
    static func randomChannelSecret() -> Data {
        SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    }

    var body: some View {
        NavigationStack {
            List {
                optionRow(
                    "Create a Private Channel", subtitle: "Gets a new random key. Share it with members from the channel's QR code.",
                    systemImage: "plus.circle.fill"
                ) { route = .createPrivate }
                optionRow(
                    "Join a Private Channel", subtitle: "Manually enter a secret key someone shared with you.",
                    systemImage: "lock.fill"
                ) { route = .joinPrivate }
                optionRow(
                    "Join a Hashtag Channel", subtitle: "Anyone can join by name alone — no key to exchange.",
                    systemImage: "number"
                ) { route = .joinHashtag }
                #if os(iOS)
                optionRow(
                    "Scan Channel QR", subtitle: "Join a channel someone else exported from SwiftMesh.",
                    systemImage: "qrcode.viewfinder"
                ) { route = .scanQR }
                #endif
            }
            .navigationTitle("Add Channel")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .navigationDestination(item: $route) { route in
                switch route {
                case .createPrivate:
                    ChannelNameFormView(title: "Create a Private Channel", submitLabel: "Create") { name in
                        // Never name-derived: SHA256(name) is computable by
                        // anyone who guesses the name ("family", "team").
                        onSubmit(name, .explicit(Self.randomChannelSecret()))
                        dismiss()
                    }
                case .joinPrivate:
                    ChannelJoinPrivateFormView { name, secret in
                        onSubmit(name, .explicit(secret))
                        dismiss()
                    }
                case .joinHashtag:
                    ChannelNameFormView(
                        title: "Join a Hashtag Channel", submitLabel: "Join",
                        placeholder: "#channel-name", ensureHashPrefix: true
                    ) { name in
                        onSubmit(name, .deriveFromName)
                        dismiss()
                    }
                case .scanQR:
                    #if os(iOS)
                    ChannelScanQRView { name, secret in
                        onSubmit(name, .explicit(secret))
                        dismiss()
                    }
                    #else
                    EmptyView()
                    #endif
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    // LocalizedStringKey, not String: a String parameter made these rows
    // (and the form below) show English in every language, because Text
    // only looks up a translation for a literal or a localized key.
    private func optionRow(_ title: LocalizedStringKey, subtitle: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage).font(.title2).frame(width: 28).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
    }
}

/// Shared name-only form for Create Private and Join Hashtag — the only
/// difference between them is which `ChannelSecret` strategy the caller
/// passes to `onSubmit` above, so the form itself doesn't need to know.
private struct ChannelNameFormView: View {
    let title: LocalizedStringKey
    let submitLabel: LocalizedStringKey
    var placeholder: LocalizedStringKey = "Channel name"
    var ensureHashPrefix: Bool = false
    let onSubmit: (String) -> Void

    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                TextField(placeholder, text: $name)
                    #if os(iOS)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    #endif
            }
            Button(submitLabel) {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                onSubmit(ensureHashPrefix && !trimmed.hasPrefix("#") ? "#\(trimmed)" : trimmed)
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .formStyle(.grouped)
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

#if os(iOS)
/// Scans a `meshcore://channel/<name>/<secretHex>` QR — the same format
/// ChannelQRView exports (see its header: a SwiftMesh-only convention,
/// only round-trips with itself for now).
private struct ChannelScanQRView: View {
    let onSubmit: (String, Data) -> Void
    @State private var errorText: String?

    var body: some View {
        VStack(spacing: 16) {
            QRScannerView { scanned in
                guard let (name, secret) = ChannelLinkParsing.parse(scanned) else {
                    // Contact QR codes (meshcore://contact/add?… or a card)
                    // look alike to people; say which one this is.
                    if let contact = ContactLink.parse(scanned) {
                        errorText = String(localized: "That's a contact QR code for \(contact.displayName), not a channel. Add it from Contacts > Import Contact from QR, or scan it with the Camera app.")
                    } else {
                        errorText = String(localized: "That QR code isn't a channel key SwiftMesh recognizes.")
                    }
                    return
                }
                onSubmit(name, secret)
            }
            .frame(height: 320)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary))
            .padding(.horizontal)
            if let errorText {
                Text(errorText).font(.caption).foregroundStyle(Color.accessibleError)
            }
        }
        .navigationTitle("Scan Channel QR")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif

/// Joining a private channel needs the exact secret its creator has — a
/// name alone would silently derive a different (wrong) key.
private struct ChannelJoinPrivateFormView: View {
    let onSubmit: (String, Data) -> Void

    @State private var name = ""
    @State private var secretHex = ""
    @State private var errorText: String?

    var body: some View {
        Form {
            Section {
                TextField("Channel name", text: $name)
                    #if os(iOS)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    #endif
                TextField("Secret key (hex)", text: $secretHex)
                    #if os(iOS)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    #endif
            }
            Button("Join") {
                let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let secret = Data(hexString: secretHex.trimmingCharacters(in: .whitespacesAndNewlines)), !secret.isEmpty else {
                    errorText = "Secret key must be valid hex."
                    return
                }
                onSubmit(trimmedName, secret)
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || secretHex.isEmpty)
            if let errorText {
                Text(errorText).font(.caption).foregroundStyle(Color.accessibleError)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Join a Private Channel")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
