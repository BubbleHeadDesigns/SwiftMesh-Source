import MeshCore
import PhotosUI
import SwiftUI

struct TransferExpiry: View {
    let date: Date
    var waiting = false

    var body: some View {
        HStack(spacing: 4) {
            Text(waiting ? "Idle timeout in" : "Expires in")
            Text(timerInterval: min(Date.now, date)...date, countsDown: true)
                .monospacedDigit()
                .fixedSize()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

struct DirectMediaButton: View {
    let contact: PersistedContact
    let connection: DeviceConnection
    let messaging: MessagingCenter
    @State private var showing = false

    var body: some View {
        let pending = messaging.peerMedia.sharing.pending != nil
        Button("Photos and transfers", systemImage: pending ? "paperclip.circle.fill" : "paperclip") {
            showing = true
        }
        .labelStyle(.iconOnly)
        .frame(minWidth: 36, minHeight: 40)
        .accessibilityValue(pending ? "Request awaiting review" : "")
        .sheet(isPresented: $showing) {
            DirectMediaSheet(contact: contact, connection: connection, messaging: messaging)
                .frame(minWidth: 300, minHeight: 400)
        }
    }
}

private struct DirectMediaSheet: View {
    let contact: PersistedContact
    let connection: DeviceConnection
    let messaging: MessagingCenter
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Draft?
    @State private var error: String?
    @State private var submission: Task<Void, Never>?
    private var media: PeerMediaDownload { messaging.peerMedia }

    private var connectedSession: MeshCoreSession? {
        connection.state == .connected ? connection.currentSession : nil
    }

    private struct Draft {
        let photo: OutgoingPhoto
        let preview: CGImage
        let session: MeshCoreSession
        let target: MediaTarget
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(contact.advertisedName)
                    if media.sharing.messageID == nil {
                        if let draft {
                            review(draft)
                        } else {
                            DirectPhotoPicker { photo, preview in
                                guard let session = connectedSession, let local = connection.selfInfo?.publicKey,
                                      let peer = Data(hexString: contact.publicKeyHex) else {
                                    error = "Reconnect and refresh contacts."
                                    return
                                }
                                let target = MediaTarget(profile: connection.profileID, identity: local, peer: peer)
                                error = nil
                                draft = Draft(photo: photo, preview: preview, session: session, target: target)
                            }
                            .id(connectedSession.map(ObjectIdentifier.init))
                            .disabled(connectedSession == nil)
                            if connectedSession == nil { Text("Connect the radio to choose a photo.") }
                        }
                        if let error { Text(error).foregroundStyle(.secondary) }
                    }
                } header: {
                    Text("Direct chat")
                } footer: {
                    Text("Announce a photo to a nearby contact. Review each request before sharing. Nearby radios can receive any approved attachment.")
                }

                if let id = media.sharing.messageID {
                    Section("Outgoing") {
                        if media.sharing.recipient == Data(hexString: contact.publicKeyHex) {
                            Label(media.sharing.kind == .photo ? "Photo" : "Voice clip",
                                  systemImage: media.sharing.kind == .photo ? "photo" : "waveform")
                            MediaShareControls(sharing: media.sharing, messageID: id, radio: connection.selfInfo)
                        } else {
                            Text("Sharing in another chat on this radio.")
                            if let date = media.sharing.expiresAt { TransferExpiry(date: date) }
                            ConfirmTransferRemoval(outgoing: true) {
                                media.sharing.stopSharing(messageID: id)
                            }.id(id)
                        }
                    }
                }
                if let parts = media.parts {
                    Section("Incoming") {
                        if parts.offer.peer == Data(hexString: contact.publicKeyHex) {
                            PeerMediaControls(download: media, offer: parts.offer, radio: connection.selfInfo)
                        } else {
                            Text("Another chat has an active download or preview.")
                            if let date = media.expiresAt {
                                TransferExpiry(date: date, waiting: media.phase == .receiving)
                            }
                            ConfirmTransferRemoval(outgoing: false) {
                                media.discard(transferID: parts.transferID)
                            }.id(parts.transferID)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Photos and transfers")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
        .onChange(of: connectedSession.map(ObjectIdentifier.init)) {
            guard draft != nil else { return }
            submission?.cancel()
            submission = nil
            draft = nil
            error = "The radio connection changed. Choose the photo again."
        }
        .onDisappear { submission?.cancel() }
    }

    @ViewBuilder private func review(_ draft: Draft) -> some View {
        let photo = draft.photo
        DirectPhotoPreview(photo: photo, preview: draft.preview)
        if let radio = connection.selfInfo, let seconds = photo.airtime(Array(photo.packets.indices), radio: radio) {
            Text("Minimum photo airtime \(seconds, specifier: "%.2f") s, excluding mesh overhead.")
        } else { Text("Airtime estimate unavailable.") }
        Button("Choose another photo") { self.draft = nil; error = nil }.disabled(submission != nil)
        Button("Send announcement", systemImage: "paperplane") {
            submission = Task {
                let queued = await messaging.announceMedia(photo, contact: contact, target: draft.target,
                                                            expectedSession: draft.session)
                guard !Task.isCancelled else { return }
                submission = nil
                if queued { dismiss() }
                else { error = "Couldn’t announce. Check the original radio and the contact’s zero-hop path." }
            }
        }.disabled(submission != nil)
    }
}

struct ConfirmTransferRemoval: View {
    let outgoing: Bool
    let remove: () -> Void
    @State private var confirming = false

    var body: some View {
        Button(outgoing ? "Stop previous share" : "Discard other download", role: .destructive) {
            confirming = true
        }
        .confirmationDialog(outgoing ? "Stop sharing the previous attachment?" : "Discard the other download?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button(outgoing ? "Stop sharing" : "Discard download", role: .destructive, action: remove)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(outgoing
                 ? "This removes the attachment from memory. Packets already queued may still go out."
                 : "This removes the preview and any downloaded pieces. You’ll need to request them again.")
        }
    }
}

struct DirectPhotoPicker: View {
    let prepared: (OutgoingPhoto, CGImage) -> Void
    @State private var item: PhotosPickerItem?
    @State private var error: String?

    var body: some View {
        if item == nil {
            PhotosPicker(selection: $item, matching: .images) {
                Label("Choose photo", systemImage: "photo")
            }
            if let error { Text(error).foregroundStyle(.secondary) }
        } else {
            ProgressView("Preparing photo…")
                .task(id: item) { await prepare() }
            Button("Cancel preparation", role: .cancel) { item = nil }
        }
    }

    private func prepare() async {
        guard let selection = item else { return }
        error = nil
        let input = try? await selection.loadTransferable(type: Data.self)
        guard !Task.isCancelled, item == selection else { return }
        let job = Task.detached(priority: .userInitiated) { () -> (OutgoingPhoto, CGImage)? in
            guard let input, !Task.isCancelled, let photo = OutgoingPhoto(input: input),
                  !Task.isCancelled, let preview = photo.preview else { return nil }
            return (photo, preview)
        }
        let result = await withTaskCancellationHandler {
            await job.value
        } onCancel: { job.cancel() }
        guard !Task.isCancelled, item == selection else { return }
        item = nil
        guard let (photo, preview) = result else {
            error = "Couldn’t prepare this photo. Check that it’s downloaded or choose another image."
            return
        }
        prepared(photo, preview)
    }
}

struct DirectPhotoPreview: View {
    let photo: OutgoingPhoto
    let preview: CGImage

    var body: some View {
        Image(decorative: preview, scale: 1).resizable().scaledToFit().frame(maxHeight: 240)
        Text("\(photo.width) × \(photo.height) · \(photo.byteCount) bytes · \(photo.packets.count) packets")
    }
}
