//
//  ChannelQRView.swift
//  SwiftMesh
//
//  Shows a channel's name+secret as a QR code and a shareable URI, so
//  someone else can scan or paste their way onto the same channel. The
//  `meshcore://channel/<name>/<secretHex>` scheme is SwiftMesh's own
//  invention — not verified against what other MeshCore apps use for
//  channel-sharing links, so it will only round-trip with itself until
//  checked against a real client.
//

import SwiftUI

struct ChannelQRView: View {
    let channel: PersistedChannel
    @Environment(\.dismiss) private var dismiss

    /// The name is percent-encoded: a channel called "#Ops/West" or one
    /// with a space used to produce a link whose path split on the wrong
    /// "/" (or wasn't a valid URL at all). `ChannelLinkParsing.parse`
    /// decodes it back.
    private var uriString: String {
        let encodedName = channel.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? channel.name
        return "meshcore://channel/\(encodedName)/\(channel.secretHex)"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let image = QRCodeGenerator.image(for: uriString) {
                    image.interpolation(.none).resizable().scaledToFit().frame(maxWidth: 260)
                        .accessibilityLabel("QR code for the \(channel.name) channel key")
                }
                Text(channel.name).font(.headline)
                Text(uriString).font(.caption.monospaced()).textSelection(.enabled).multilineTextAlignment(.center)
                ShareLink(item: uriString)
            }
            .padding()
            .navigationTitle("Channel Key")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
    }
}
