import SwiftUI
import MeshCore

struct MediaShareControls: View {
    let sharing: MediaSharing
    let messageID: UUID
    let radio: SelfInfo?
    @State private var confirmation: MediaSharing.Request?

    var body: some View {
        if sharing.messageID == messageID {
            VStack(alignment: .leading, spacing: 5) {
                if let request = sharing.pending {
                    Text(request.indices.count == 1 ? "Unverified request · 1 packet" : "Unverified request · \(request.indices.count) packets")
                    if let radio, let cost = sharing.airtime(request, radio: radio) {
                        Text("Minimum airtime \(cost, specifier: "%.2f") s")
                    }
                    Button("Review request") { confirmation = request }
                    Button("Decline") { sharing.decline() }
                } else if sharing.sending {
                    Text("Packets submitted · \(sharing.sent) of \(sharing.total)")
                } else if sharing.failed {
                    Text("Transfer interrupted. Waiting for another request.")
                } else if sharing.total > 0 {
                    Text(sharing.sent == 1 ? "1 packet submitted. Delivery unconfirmed." : "\(sharing.sent) packets submitted. Delivery unconfirmed.")
                } else {
                    Text("Waiting for a nearby request")
                }
                if let date = sharing.expiresAt {
                    TransferExpiry(date: date)
                }
                Button("Stop sharing", role: .destructive) { sharing.clear() }
            }
            .buttonStyle(.bordered)
            .alert(sharing.kind == .photo ? "Share photo over the air?" : "Share audio over the air?", isPresented: Binding(
                get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
            ), presenting: confirmation) { request in
                Button(sharing.kind == .photo ? "Send photo" : "Send audio") { sharing.approve(request) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The requester’s key prefix can be copied. Nearby radios can receive this attachment. Send only if you expect this request.")
            }
        } else {
            Text("Attachment no longer available.")
        }
    }
}
