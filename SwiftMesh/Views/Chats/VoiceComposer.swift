import MeshCore
import SwiftUI

struct VoiceComposerButton: View {
    let contact: PersistedContact
    let connection: DeviceConnection
    let messaging: MessagingCenter
    @State private var showing = false

    var body: some View {
        Button("Record voice clip", systemImage: "mic") { showing = true }
            .labelStyle(.iconOnly)
            .frame(minWidth: 36, minHeight: 40)
            .sheet(isPresented: $showing) {
                VoiceComposer(contact: contact, connection: connection, messaging: messaging)
                    .frame(minWidth: 300, minHeight: 400)
            }
    }
}

struct VoiceComposer: View {
    let contact: PersistedContact
    let connection: DeviceConnection
    let messaging: MessagingCenter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var capture = VoiceCapture()
    @State private var mode: UInt8 = 1
    @State private var target: MediaTarget?
    @State private var originalSession: MeshCoreSession?
    @State private var announcing = false
    @State private var submission: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(contact.advertisedName)
                    if let id = messaging.peerMedia.sharing.messageID {
                        Text("Another attachment is available on this radio.")
                        ConfirmTransferRemoval(outgoing: true) {
                            messaging.peerMedia.sharing.stopSharing(messageID: id)
                        }.id(id)
                    } else if let clip = capture.clip {
                        review(clip)
                    } else {
                        record
                    }
                    if let error = capture.error { Text(error).foregroundStyle(.secondary) }
                } footer: {
                    Text("Send announces the clip to this nearby contact. Approve each audio request in the chat within ten minutes. Nearby radios can hear approved audio and the requester’s key prefix.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Voice clip")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { discard(); dismiss() }
                }
            }
        }
        .onDisappear { discard() }
        .onChange(of: scene) { _, phase in
            if phase == .background || (phase != .active && capture.recording) { discard() }
        }
    }

    @ViewBuilder private var record: some View {
        Picker("Codec2 bit rate", selection: $mode) {
            Text("700C · Low airtime").tag(UInt8(0))
            Text("1200 · Balanced").tag(UInt8(1))
            Text("2400 · Higher detail").tag(UInt8(2))
            Text("3200 · Highest rate").tag(UInt8(6))
        }.disabled(capture.recording || capture.busy)
        ProgressView(value: min(capture.elapsed, 30), total: 30) {
            Text("\(capture.elapsed, specifier: "%.1f") of 30 s")
        }
        if capture.busy {
            ProgressView()
        } else if capture.recording {
            Button("Stop recording", systemImage: "stop.circle.fill") { capture.finish(mode: mode) }
        } else {
            Button("Record", systemImage: "mic.fill") {
                guard let session = connection.currentSession, let radio = connection.selfInfo,
                      let peer = Data(hexString: contact.publicKeyHex), peer.count == 32 else {
                    capture.error = "Connect the radio and refresh contacts before recording."
                    return
                }
                originalSession = session
                target = MediaTarget(profile: connection.profileID, identity: radio.publicKey, peer: peer)
                capture.start(mode: mode)
            }
        }
    }

    @ViewBuilder private func review(_ clip: OutgoingVoice) -> some View {
        VoicePlayerControls(player: capture.preview, local: true)
        LabeledContent("Audio packets", value: clip.packets.count.formatted())
        if let radio = connection.selfInfo, let cost = clip.airtime(Array(clip.packets.indices), radio: radio) {
            Text("Minimum audio airtime \(cost, specifier: "%.2f") s, excluding mesh overhead.")
        } else {
            Text("Airtime estimate unavailable.")
        }
        Button("Record again") { discard() }.disabled(announcing)
        Button("Send announcement", systemImage: "paperplane") {
            guard let target, let originalSession else { return }
            capture.preview.stop()
            announcing = true
            submission = Task {
                let sent = await messaging.announceMedia(clip, contact: contact, target: target,
                                                         expectedSession: originalSession)
                guard !Task.isCancelled else { return }
                announcing = false
                if sent { dismiss() }
                else { capture.error = "Couldn’t announce. Check the original radio and the contact’s zero-hop path." }
            }
        }.disabled(announcing)
    }

    private func discard() {
        submission?.cancel()
        submission = nil
        announcing = false
        capture.discard()
        target = nil
        originalSession = nil
    }
}
