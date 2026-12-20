//
//  MeshCoreLinkImportView.swift
//  SwiftMesh
//
//  Handles a meshcore:// link opened from outside the app — tapped in
//  Messages, Safari, or shared from another app. SwiftMesh already produced
//  and parsed these links for QR scan/paste import, but never registered
//  the URL scheme itself (see project.yml's CFBundleURLTypes), so a tapped
//  link did nothing; MeshCore One added exactly this deep-link support
//  recently. Reuses the same parsing the manual flows already use
//  (ContactImportView.decodeCardData, ChannelLinkParsing.parse) rather than
//  duplicating it, and routes a channel link through ChannelsManageView's
//  own join logic (slot selection, retry, local mirroring) instead of
//  re-implementing it here.
//

import SwiftUI
import MeshCore
import SwiftData

struct MeshCoreLinkImportView: View {
    let connection: DeviceConnection
    let services: DeviceServices
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        switch kind {
        case let .channel(name, secret):
            ChannelsManageView(connection: connection, services: services, pendingJoin: (name: name, secret: secret))
        case .contact:
            ContactLinkConfirmView(connection: connection, services: services, url: url)
        case .unrecognized:
            NavigationStack {
                ContentUnavailableView(
                    "Unrecognized Link",
                    systemImage: "questionmark.circle",
                    description: Text("This isn't a SwiftMesh contact or channel link.")
                )
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                }
            }
        }
    }

    private enum Kind {
        case contact
        case channel(name: String, secret: Data)
        case unrecognized
    }

    private var kind: Kind {
        let raw = url.absoluteString
        if let parsed = ChannelLinkParsing.parse(raw) {
            return .channel(name: parsed.name, secret: parsed.secret)
        }
        if ContactLink.parse(raw) != nil {
            return .contact
        }
        return .unrecognized
    }
}

/// Shared with ChannelScanQRView's own parsing (same meshcore://channel/
/// <name>/<secretHex> convention it scans from a QR), so a tapped link and
/// a scanned QR agree on what counts as valid by construction rather than
/// by keeping two copies in sync by hand.
enum ChannelLinkParsing {
    static func parse(_ raw: String) -> (name: String, secret: Data)? {
        guard raw.hasPrefix("meshcore://channel/") else { return nil }
        let remainder = raw.dropFirst("meshcore://channel/".count)
        let parts = remainder.split(separator: "/", maxSplits: 1)
        // Exactly one 16-byte MeshCore channel key. Any non-empty length used
        // to be accepted; a 1-byte "secret" from a link or QR code was then
        // zero-padded into a trivially guessable key.
        guard parts.count == 2, let secret = Data(hexString: String(parts[1])), secret.count == 16 else { return nil }
        // ChannelQRView percent-encodes the name; older links (and other
        // clients) may not, and `removingPercentEncoding` is a no-op for
        // those.
        let rawName = String(parts[0])
        let name = (rawName.removingPercentEncoding ?? rawName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 32 else { return nil }
        return (name, secret)
    }
}

/// Confirms a contact link before writing it to the node. Shows who is
/// being added, waits for the node if it is still reconnecting (opening a
/// link from the Camera or Safari often brings the app back while
/// Bluetooth is reconnecting), and after the write reads the node's
/// contact list back to show the contact is really there.
private struct ContactLinkConfirmView: View {
    let connection: DeviceConnection
    let services: DeviceServices
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var phase: ContactLinkAdder.Phase = .idle

    private var link: ContactLink? { ContactLink.parse(url.absoluteString) }

    var body: some View {
        NavigationStack {
            Form {
                if let link {
                    Section {
                        LabeledContent("Name", value: link.displayName)
                        if let type = link.typeTitle {
                            LabeledContent("Type", value: type)
                        }
                        if let key = link.publicKey {
                            LabeledContent("Public Key", value: String(key.hexString.prefix(16)).uppercased() + "…")
                                .font(.callout.monospaced())
                        }
                        LabeledContent("Add to", value: connection.displayName)
                    }
                }
                ContactLinkAdder.StatusSection(phase: phase)
            }
            .navigationTitle("Add Contact")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(phase.isDone ? "Done" : "Cancel") { dismiss() }
                }
                if !phase.isDone {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(phase.isBusy ? "Adding…" : "Add") { Task { await add() } }
                            .disabled(phase.isBusy || link == nil)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 300)
        #endif
    }

    private func add() async {
        guard let link else {
            phase = .failed(String(localized: "This link isn't a contact SwiftMesh can read."))
            return
        }
        await ContactLinkAdder.add(link, connection: connection, services: services, modelContext: modelContext) { phase = $0 }
    }
}

/// Adds a contact link to the connected node; shared by the link sheet and
/// Import Contact so both wait for the node, explain failures in words and
/// confirm from the node's own list.
enum ContactLinkAdder {
    enum Phase: Equatable {
        case idle
        case waitingForNode(String)
        case adding
        case added(String)
        case addedNotConfirmed(String)
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .waitingForNode, .adding: true
            default: false
            }
        }

        var isDone: Bool {
            switch self {
            case .added, .addedNotConfirmed: true
            default: false
            }
        }
    }

    /// How long to wait for a node that is connecting or reconnecting.
    static let connectWait: Duration = .seconds(20)

    @MainActor
    static func add(
        _ link: ContactLink,
        connection: DeviceConnection,
        services: DeviceServices,
        modelContext: ModelContext,
        update: (Phase) -> Void
    ) async {
        guard let session = await readySession(connection, update: update) else {
            update(.failed(String(localized: "\(connection.displayName) isn't connected. Connect it, then tap Add again.")))
            return
        }
        update(.adding)
        do {
            try await link.add(to: session)
        } catch {
            update(.failed(message(for: error)))
            return
        }
        await services.contacts.refreshAfterAdding(session: session, deviceProfileID: connection.profileID, publicKey: link.publicKey)
        if let key = link.publicKey, isStored(publicKeyHex: key.hexString, profileID: connection.profileID, modelContext: modelContext) {
            update(.added(String(localized: "\(link.displayName) is now a contact on \(connection.displayName).")))
        } else {
            update(.addedNotConfirmed(String(localized: "\(connection.displayName) accepted \(link.displayName), but it didn't show up when SwiftMesh read the contact list back. Check Contacts after the next sync.")))
        }
    }

    /// The live session, waiting up to `connectWait` while the node is
    /// connecting or reconnecting. Nil if it never connects.
    @MainActor
    static func readySession(_ connection: DeviceConnection, update: (Phase) -> Void) async -> MeshCoreSession? {
        if connection.state == .connected, let session = connection.currentSession { return session }
        update(.waitingForNode(String(localized: "Waiting for \(connection.displayName) to connect…")))
        let deadline = ContinuousClock.now + connectWait
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return nil }
            if connection.state == .connected, let session = connection.currentSession { return session }
        }
        return nil
    }

    @MainActor
    static func isStored(publicKeyHex: String, profileID: String, modelContext: ModelContext) -> Bool {
        let descriptor = FetchDescriptor<PersistedContact>(predicate: #Predicate {
            $0.deviceProfileID == profileID && $0.publicKeyHex == publicKeyHex
        })
        return ((try? modelContext.fetchCount(descriptor)) ?? 0) > 0
    }

    /// Words for a failed add, instead of "timeout" or "deviceError(code: 3)".
    static func message(for error: Error) -> String {
        switch error as? MeshCoreError {
        case .timeout?:
            return String(localized: "Your node didn't answer. Make sure it's connected and in range, then try again.")
        case .notConnected?:
            return String(localized: "Your node isn't connected. Connect it, then try again.")
        case let .deviceError(code)?:
            if ErrorCode(rawValue: code) == .tableFull {
                return String(localized: "Your node's contact list is full. Remove a contact, then try again.")
            }
            let detail = ErrorCode(rawValue: code)?.summary ?? String(localized: "error \(code)")
            return String(localized: "Your node refused the contact: \(detail).")
        default:
            return String(localized: "Couldn't add the contact: \(error.localizedDescription)")
        }
    }

    struct StatusSection: View {
        let phase: Phase

        var body: some View {
            switch phase {
            case .idle:
                EmptyView()
            case let .waitingForNode(text):
                Section { Label { Text(text) } icon: { ProgressView() } }
            case .adding:
                Section { Label { Text("Adding…") } icon: { ProgressView() } }
            case let .added(text):
                Section {
                    Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            case let .addedNotConfirmed(text):
                Section {
                    Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            case let .failed(text):
                Section {
                    Label(text, systemImage: "xmark.octagon.fill").foregroundStyle(Color.accessibleError)
                }
            }
        }
    }
}
