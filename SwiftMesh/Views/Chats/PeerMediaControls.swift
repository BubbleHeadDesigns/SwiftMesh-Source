import SwiftUI
import MeshCore

struct PeerMediaControls: View {
    let download: PeerMediaDownload
    let offer: PeerMediaOffer
    var radio: SelfInfo? = nil
    @State private var confirming = false
    @State private var reviewed: [UInt8] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let current = download.parts {
                if current.offer == offer {
                    status(current)
                    if let date = download.expiresAt {
                        TransferExpiry(date: date, waiting: download.phase == .receiving)
                    }
                    Button(download.phase == .ready ? "Close preview" : "Cancel download") {
                        download.cancel()
                    }
                } else {
                    Text("Close the other media transfer first.")
                }
            } else {
                requestButton(offer.voice == nil ? "Request photo" : "Request voice clip")
            }
        }
        .buttonStyle(.bordered)
        .onChange(of: download.expiresAt) { _, _ in confirming = false }
        .confirmationDialog(offer.voice == nil ? "Request nearby photo?" : "Request nearby voice clip?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Send request") { download.start(offer, reviewed: reviewed) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Nearby radios can hear your key prefix, the request and the reply. SwiftMesh can’t verify the sender. Cancelling stops local reception only. Requires a zero-hop contact. \(cost)")
        }
    }

    private var cost: String {
        let missing = reviewed.count
        guard let voice = offer.voice, let radio,
              let seconds = voice.airtime(pieces: missing, bandwidth: radio.radioBandwidth,
                                          sf: Int(radio.radioSpreadingFactor), rate: Int(radio.radioCodingRate))
        else { return String(localized: "\(missing) pieces requested.") }
        let time = seconds.formatted(.number.precision(.fractionLength(1)))
        return String(localized: "\(missing) pieces. About \(time) s of airtime at full packet size, excluding mesh overhead.")
    }

    private func requestButton(_ title: LocalizedStringKey) -> some View {
        Button(title) {
            reviewed = download.requestedIndices(for: offer)
            confirming = true
        }
    }

    @ViewBuilder private func status(_ current: PeerMediaParts) -> some View {
        switch download.phase {
        case .idle: EmptyView()
        case .checking: Text("Checking nearby contact…")
        case .receiving, .paused:
            ProgressView(value: Double(current.parts.count), total: Double(offer.count)) {
                Text("Received \(current.parts.count) of \(offer.count) pieces")
            }
            if download.phase == .paused {
                Text("Download stalled.")
                requestButton(current.parts.isEmpty ? "Try again" : "Request missing pieces")
            }
        case .unavailable:
            Text("Couldn’t request attachment. Check your radio and the contact’s zero-hop path.")
            requestButton(current.parts.isEmpty ? "Try again" : "Request missing pieces")
        case .decoding: Text(offer.voice == nil ? "Checking image…" : "Decoding voice…")
        case .invalid:
            Text("Invalid or unsupported attachment.")
            requestButton("Request again")
        case .ready:
            if offer.voice != nil {
                VoicePlayerControls(player: download.playback)
            } else if let preview = download.preview {
                Image(decorative: preview, scale: 1).resizable().scaledToFit().frame(maxWidth: 280)
                Text("Unverified photo · Temporary preview")
            }
        }
    }
}

struct VoicePlayerControls: View {
    let player: PeerVoicePlayback
    var local = false
    @Environment(\.scenePhase) private var scene

    var body: some View {
        VStack(alignment: .leading) {
            Text(local ? "Encoded preview" : "Unverified voice · Temporary preview")
            ProgressView(value: player.elapsed, total: max(0.01, player.duration)) {
                Text("\(player.elapsed, specifier: "%.1f") of \(player.duration, specifier: "%.1f") s")
            }
            HStack {
                Button(player.playing ? "Pause" : "Play",
                       systemImage: player.playing ? "pause.fill" : "play.fill") { player.toggle() }
                Button("Stop", systemImage: "stop.fill") { player.stop() }
                    .disabled(!player.playing && player.elapsed == 0)
            }
            if player.failed { Text("Couldn’t play this clip.") }
        }
        .onDisappear { player.stop() }
        .onChange(of: scene) { _, phase in
            if phase != .active { player.stop() }
        }
    }
}
