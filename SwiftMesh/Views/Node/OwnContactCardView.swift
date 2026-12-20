//
//  OwnContactCardView.swift
//  SwiftMesh
//
//  Shows the connected node's own identity as a scannable meshcore://
//  contact card, so someone else can add this node the same way any other
//  contact is shared — SwiftMesh could already export and import OTHER
//  contacts, but had no equivalent for sharing your own.
//

import SwiftUI
import MeshCore

struct OwnContactCardView: View {
    let connection: DeviceConnection
    @Environment(\.dismiss) private var dismiss

    /// The node's own card, exported by the companion (its signed self
    /// advert), which is the form the firmware's import command accepts.
    @State private var uriString: String?
    @State private var loadError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let uriString {
                    if let image = QRCodeGenerator.image(for: uriString) {
                        image.interpolation(.none).resizable().scaledToFit().frame(maxWidth: 260)
                            .accessibilityLabel("QR code for this node's contact card")
                    }
                    Text(connection.selfInfo?.name ?? connection.displayName).font(.headline)
                    Text(uriString)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                    ShareLink(item: uriString)
                } else if let loadError {
                    ContentUnavailableView(
                        "Not Available",
                        systemImage: "qrcode",
                        description: Text(loadError)
                    )
                } else {
                    ProgressView("Asking the node for its contact card…")
                }
            }
            .padding()
            .navigationTitle("My Contact Card")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .task { await loadCard() }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 420)
        #endif
    }

    private func loadCard() async {
        guard let session = connection.currentSession else {
            loadError = "Connect to the node, then open this again."
            return
        }
        do {
            uriString = try await session.exportContact()
            loadError = nil
        } catch {
            loadError = "The node didn't return its contact card: \(error.localizedDescription)"
        }
    }
}

