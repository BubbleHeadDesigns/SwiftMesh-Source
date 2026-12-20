//
//  ContactImportView.swift
//  SwiftMesh
//
//  Imports a contact from a scanned QR code or pasted URI/hex string.
//  `exportContact()`'s format was originally guessed at here (hex vs.
//  base64, with or without a URI scheme prefix) since the vendored
//  package's docs don't spell it out beyond "typically from a QR code or
//  URI" — but the package's own response parser (PacketParser.swift,
//  `.contactURI` case) is the code that actually builds this string from
//  the device's raw response, and it always does exactly one thing:
//  `"meshcore://" + payload.hexString`. Never base64, never a URI path
//  segment. That's ground truth from the firmware-facing code, not a
//  second guess — decodeCardData below now matches it exactly instead of
//  hedging across formats that can't occur.
//

import SwiftUI
import MeshCore
import SwiftData

struct ContactImportView: View {
    let connection: DeviceConnection
    let services: DeviceServices
    @Environment(\.dismiss) private var dismiss

    @Environment(\.modelContext) private var modelContext

    @State private var pastedText = ""
    @State private var phase: ContactLinkAdder.Phase = .idle

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                #if os(iOS)
                QRScannerView { scanned in
                    pastedText = scanned
                    Task { await importCard() }
                }
                .frame(height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary))
                .padding(.horizontal)
                #endif

                Form {
                    Section("Or paste a contact URI") {
                        TextField("meshcore://…", text: $pastedText, axis: .vertical)
                        Button(phase.isBusy ? "Importing…" : "Import") {
                            Task { await importCard() }
                        }
                        .disabled(pastedText.isEmpty || phase.isBusy)
                    }
                    ContactLinkAdder.StatusSection(phase: phase)
                }
            }
            .navigationTitle("Import Contact")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(phase.isDone ? "Done" : "Cancel") { dismiss() } } }
        }
        #if os(macOS)
        // See DeviceScannerView: a List/Form-rooted sheet with no explicit
        // size can render with ~zero height on macOS instead of sizing
        // itself sensibly. Applying the same defensive fix here.
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    private func importCard() async {
        // A camera frame can deliver the same code again while an add is
        // in flight.
        guard !phase.isBusy else { return }
        guard let link = ContactLink.parse(pastedText) else {
            phase = .failed(ChannelLinkParsing.parse(pastedText) != nil
                ? String(localized: "That's a channel QR code, not a contact. Add it from Chats > Manage Channels > Scan Channel QR.")
                : String(localized: "Could not decode that as a contact card."))
            return
        }
        await ContactLinkAdder.add(link, connection: connection, services: services, modelContext: modelContext) { phase = $0 }
    }

    nonisolated static func decodeCardData(_ raw: String) -> Data? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Matches PacketParser's `.contactURI` case exactly: strip an
        // optional "<scheme>://" prefix (normally "meshcore://", but a
        // pasted/scanned string could in principle carry any scheme), then
        // the remainder is always lowercase hex.
        var payload = trimmed
        if let range = trimmed.range(of: "://") {
            payload = String(trimmed[range.upperBound...])
        }

        guard let data = Data(hexString: payload), !data.isEmpty else { return nil }
        return data
    }
}

/// A contact shared as a QR code or `meshcore://` link. Two formats are in
/// circulation:
/// - `meshcore://<hex>`: a full contact card, as exported by the firmware
///   (and by SwiftMesh's own share sheets).
/// - `meshcore://contact/add?name=<name>&public_key=<64 hex>&type=<n>`: what
///   the official MeshCore apps put in their contact QR codes. It carries no
///   path or location, so the contact is added with flood routing, the same
///   way Add Contact by public key does.
enum ContactLink: Equatable {
    case card(Data)
    case add(publicKey: Data, name: String, type: ContactType)

    static func parse(_ raw: String) -> ContactLink? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: trimmed),
           components.scheme?.lowercased() == "meshcore",
           components.host?.lowercased() == "contact",
           components.path.lowercased() == "/add" {
            let items = components.queryItems ?? []
            func value(_ name: String) -> String? {
                items.first { $0.name.lowercased() == name }?.value
            }
            guard let publicKey = value("public_key").flatMap({ ContactAddManualView.parsePublicKey($0) }) else {
                return nil
            }
            let name = value("name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // Unknown or missing types (e.g. sensors, which ContactType
            // doesn't model) are added as chat contacts.
            let type = value("type").flatMap(UInt8.init).flatMap(ContactType.init(rawValue:)) ?? .chat
            return .add(publicKey: publicKey, name: name, type: type)
        }
        if let cardData = ContactImportView.decodeCardData(trimmed) {
            return .card(cardData)
        }
        return nil
    }

    /// The contact's public key. A contact card starts with it (see
    /// ContactCardEncoding).
    var publicKey: Data? {
        switch self {
        case let .add(publicKey, _, _):
            publicKey
        case let .card(cardData):
            cardData.count >= 32 ? Data(cardData.prefix(32)) : nil
        }
    }

    /// The contact's name, or the start of its key when the link has none.
    var displayName: String {
        switch self {
        case let .add(publicKey, name, _):
            name.isEmpty ? String(publicKey.hexString.prefix(8)).uppercased() : name
        case .card:
            publicKey.map { String($0.hexString.prefix(8)).uppercased() } ?? String(localized: "Contact")
        }
    }

    var typeTitle: String? {
        guard case let .add(_, _, type) = self else { return nil }
        switch type {
        case .chat: return String(localized: "Companion")
        case .repeater: return String(localized: "Repeater")
        case .room: return String(localized: "Room")
        }
    }

    func add(to session: MeshCoreSession) async throws {
        switch self {
        case let .card(cardData):
            try await session.importContact(cardData: cardData)
        case let .add(publicKey, name, type):
            try await session.updateContact(
                publicKey: publicKey,
                type: type,
                flags: ContactFlags(rawValue: 0),
                outPathLength: 0xFF,
                outPath: Data(),
                // An unnamed contact would show up blank everywhere; fall back
                // to the key prefix, as the contact list does for unknown senders.
                advertisedName: name.isEmpty ? String(publicKey.hexString.prefix(8)) : name,
                lastAdvertisement: .now,
                latitude: 0,
                longitude: 0
            )
        }
    }
}
