//
//  MessageBubbleView.swift
//  SwiftMesh
//

import SwiftUI
import ImageIO
import MeshCore

struct MessageBubbleView: View {
    let message: PersistedMessage
    @AppStorage("observedRepeaterIDByteCount") private var observedRepeaterIDByteCount = 2
    @AppStorage(LinkPreviewFetcher.loadsReceivedPreviewsKey) private var loadsReceivedPreviews = false
    let senderName: String?
    var peerMedia: PeerMediaDownload? = nil
    var mediaRadio: SelfInfo? = nil
    var reactionPreview: String? = nil
    /// Pre-resolved, ready-to-display path hops (e.g. "KF4VE (318f) →
    /// N4RET (bf32)") — resolution needs the full contact list and thread
    /// context this view doesn't have, so ChatDetailView computes it and
    /// hands over the finished string. `nil` when Settings > Chats > Show
    /// Path Under Messages is off, or when nothing was resolvable.
    var resolvedPathSummary: String? = nil
    /// Resends this message. When set, a failed outgoing message's status
    /// becomes a one-tap resend button.
    var onRetry: (() -> Void)? = nil
    /// Group threads (channels, rooms): who to draw beside an incoming
    /// message. Drawn only on the last message of a run from one sender
    /// (`showsAvatar`); earlier ones keep the space so the run lines up.
    var avatar: MessageAvatar? = nil
    var showsAvatarSlot = false
    var showsAvatar = true
    /// False for every message after the first in a run from one sender,
    /// so the name label appears once per run.
    var showsSenderName = true
    /// The signal/hops/repeat tags, collapsed behind a small button so a
    /// conversation reads like a chat instead of a log.
    @State private var showsDetails = false
    @State private var cachedHighlightedText = AttributedString()
    @State private var highlightedSourceText: String?
    /// Warnings for the message's first link (LinkSafety), cached with the
    /// highlighted text rather than recomputed per body pass.
    @State private var cachedLinkConcerns: [LinkSafety.Concern] = []
    /// Downsampled once per message. Decoding the full-size attachment in
    /// `body` ran on the main thread on every redraw while scrolling.
    @State private var photo: PlatformImage?

    private static let avatarSize: CGFloat = 32
    /// Avatar, bubble and the gap beside it; bubbles wrap within this.
    private static let maxRowWidth: CGFloat = 620

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if message.isOutgoing { Spacer(minLength: 48) }
            if !message.isOutgoing && showsAvatarSlot {
                Group {
                    if showsAvatar, let avatar {
                        switch avatar {
                        // A contact with no photo or colour of its own gets
                        // initials, so each sender has their own colour
                        // (matching senderTint) instead of the shared type colour.
                        case let .contact(contact) where contact.avatarImageData != nil || contact.avatarColorHex != nil:
                            NodeAvatar(contact: contact, size: Self.avatarSize)
                        case let .contact(contact): InitialsAvatar(name: contact.advertisedName, size: Self.avatarSize)
                        case let .initials(name): InitialsAvatar(name: name, size: Self.avatarSize)
                        }
                    } else {
                        Color.clear
                    }
                }
                .frame(width: Self.avatarSize, height: Self.avatarSize)
            }
            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
                if showsSenderName, let senderName {
                    Text(senderName)
                        .font(.caption.bold())
                        .foregroundStyle(senderTint ?? Color.accentColor)
                        .padding(.horizontal, 4)
                }
                if message.isBookmarked {
                    Image(systemName: "bookmark.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Bookmarked message")
                }
                if message.isRoomAnnouncement {
                    Label("Room announcement", systemImage: "megaphone.fill")
                        .font(.caption2.bold())
                        .foregroundStyle(Color.accentColor)
                }
                if message.isMention {
                    Label("Mentions you", systemImage: "at.circle.fill")
                        .font(.caption2.bold())
                        .foregroundStyle(.orange)
                }
                bubble

                // Problems stay visible outside the bubble, where the red
                // reads clearly and the resend button is easy to hit.
                if message.isOutgoing, message.deliveryStatus == .failed {
                    deliveryIndicator
                        .font(.caption2)
                }

                if !message.reactions.isEmpty {
                    Text(message.reactions.map(\.emoji).joined(separator: " "))
                        .font(.caption)
                }

                // Translate lives in the long-press menu now (a button under
                // every message was visual noise); the result shows here.
                if let translation = MessageTranslationStore.shared.states[message.id] {
                    translationView(translation)
                }
            }
            if !message.isOutgoing { Spacer(minLength: 48) }
        }
        // A long message spread across a wide conversation pane (iPad, the
        // unfolded Duo) was hard to read; wrap it at a comfortable width.
        .frame(maxWidth: Self.maxRowWidth, alignment: message.isOutgoing ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: message.isOutgoing ? .trailing : .leading)
        .onAppear { refreshHighlightedText() }
        .task(id: message.id) { await loadPhoto() }
        .onChange(of: message.text) { _, _ in refreshHighlightedText() }
        .sensoryFeedback(trigger: message.deliveryStatus) { old, new in
            // Only a change seen while on screen — a bubble scrolling into
            // view doesn't buzz for an acknowledgement that came earlier.
            guard Self.hapticsEnabled, old != new else { return nil }
            switch new {
            case .acknowledged: return .success
            case .failed: return .error
            default: return nil
            }
        }
    }

    private static var hapticsEnabled: Bool {
        UserDefaults.standard.object(forKey: "hapticsEnabled") == nil || UserDefaults.standard.bool(forKey: "hapticsEnabled")
    }

    /// Sent messages are filled with the accent color (white text); received
    /// ones a soft grey, like Messages.
    private var bubble: some View {
        VStack(alignment: .leading, spacing: 5) {
            bubbleContent
            footer
            if showsDetails {
                metadataRow
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let resolvedPathSummary {
                Label(resolvedPathSummary, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.caption2)
                    .foregroundStyle(secondaryInk)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background { bubbleBackground }
        .foregroundStyle(message.isOutgoing ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        // Links and mentions inside a filled bubble use its ink color, not
        // the accent (which would vanish on an accent background).
        .tint(message.isOutgoing ? .white : .accentColor)
        // A bare stack has no filled shape to hit-test (confirmed live on
        // macOS); this makes the whole padded bubble tappable.
        .contentShape(Rectangle())
    }

    /// Sent: an accent gradient. Received: a raised card, washed with the
    /// sender's colour in group threads so each person's messages stand
    /// apart.
    @ViewBuilder
    private var bubbleBackground: some View {
        if message.isOutgoing {
            Self.bubbleShape
                .fill(LinearGradient(colors: [Color.accentColor.opacity(0.85), Color.accentColor],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: Color.accentColor.opacity(0.3), radius: 4, y: 2)
        } else {
            ZStack {
                Self.bubbleShape.fill(.background.secondary)
                Self.bubbleShape.fill((senderTint ?? .gray).opacity(senderTint == nil ? 0.12 : 0.2))
            }
            .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
        }
    }

    /// The sender's colour in group threads (the same one their initials
    /// avatar uses); nil in direct chats.
    private var senderTint: Color? {
        guard !message.isOutgoing, showsAvatarSlot, let senderName else { return nil }
        if case let .contact(contact) = avatar {
            return contact.avatarColorHex.flatMap(Color.init(hexRGB:)) ?? InitialsAvatar.color(for: contact.advertisedName)
        }
        return InitialsAvatar.color(for: senderName)
    }

    private var secondaryInk: AnyShapeStyle {
        message.isOutgoing ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary)
    }

    /// Status colors (green/amber) don't read on the accent fill of a sent
    /// bubble, so there they become white; received bubbles keep them.
    private func onBubble(_ color: Color) -> Color {
        message.isOutgoing ? .white : color
    }

    private var hasDetails: Bool {
        message.snr != nil || message.pathLength != nil || message.heardRepeats > 0
            || (message.isOutgoing && message.kind == .channel)
    }

    /// Time, a details toggle, and (for sent messages) a delivery icon.
    private var footer: some View {
        HStack(spacing: 6) {
            Text(message.senderTimestamp, style: .time)
            if hasDetails {
                Button {
                    withAnimation(.snappy) { showsDetails.toggle() }
                } label: {
                    Image(systemName: message.snr != nil ? "cellularbars" : "info.circle",
                          variableValue: message.snr.map(Self.signalLevel(snr:)))
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showsDetails ? "Hide message details" : "Show message details")
            }
            if message.isOutgoing, message.deliveryStatus != .failed, message.deliveryStatus != .notApplicable {
                deliveryIcon
            }
        }
        .font(.caption2)
        .foregroundStyle(secondaryInk)
    }

    /// The compact delivery mark in the footer; the full wording is its
    /// accessibility label and shows in the details tags.
    private var deliveryIcon: some View {
        let (symbol, label): (String, LocalizedStringKey) = switch message.deliveryStatus {
        case .sending: ("circle.dotted", "Sending")
        case .sent where message.kind == .channel: ("antenna.radiowaves.left.and.right", "Sent to node · relay unconfirmed")
        case .sent: ("checkmark", "Sent")
        case .acknowledged: ("checkmark.circle.fill", "Recipient acknowledged")
        default: ("circle", "")
        }
        return Image(systemName: symbol)
            .contentTransition(.symbolEffect(.replace))
            .symbolEffect(.pulse, isActive: message.deliveryStatus == .sending)
            .symbolEffect(.bounce, value: message.deliveryStatus == .acknowledged)
            .accessibilityLabel(Text(label))
    }

    @ViewBuilder
    private var bubbleContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            if message.imageData != nil {
                // Reserve the thumbnail space before decoding finishes, so loading
                // a photo above the viewport doesn't move the reading position.
                ZStack {
                    if let photo {
                        #if canImport(UIKit)
                        Image(uiImage: photo).resizable().scaledToFit()
                        #elseif canImport(AppKit)
                        Image(nsImage: photo).resizable().scaledToFit()
                        #endif
                    } else {
                        Image(systemName: "photo").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 220)
                .frame(height: 220)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Photo message")
            }
            if let decoded = ChatCompression.display(message) {
                Text(verbatim: decoded)
                Label("Compressed text", systemImage: "arrow.down.right.and.arrow.up.left")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if let reactionPreview {
                Text(verbatim: reactionPreview)
            } else if let report = MECPReport.parse(messageText: message.text, isChannel: message.kind == .channel) {
                MECPReportCard(report: report)
            } else if !message.text.isEmpty {
                if message.kind != .room, let media = PeerMediaAnnouncement.parse(
                    message.text, channelSender: message.kind == .channel && !message.isOutgoing
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        switch media {
                        case let .image(format, width, height, bytes):
                            Label("\(format) image · \(width) × \(height) · \(bytes) bytes", systemImage: "photo")
                        case let .voice(seconds):
                            Label("Voice clip · \(seconds) s", systemImage: "waveform")
                        }
                        if message.isOutgoing, message.kind == .direct, let peerMedia {
                            MediaShareControls(sharing: peerMedia.sharing, messageID: message.id, radio: mediaRadio)
                        } else if let peerMedia, let offer = PeerMediaOffer(message) {
                            PeerMediaControls(download: peerMedia, offer: offer, radio: mediaRadio)
                        } else {
                            Text("Announcement only. SwiftMesh can’t fetch this attachment.")
                        }
                    }
                    .font(.caption)
                }
                Text(cachedHighlightedText.characters.isEmpty ? AttributedString(message.text) : cachedHighlightedText)
            }
            if !cachedLinkConcerns.isEmpty {
                let isBlocked = cachedLinkConcerns.contains(where: \.isBlock)
                Label(
                    isBlocked ? "Blocked link" : "Suspicious link: \(cachedLinkConcerns.map(\.explanation).joined(separator: "; "))",
                    systemImage: isBlocked ? "hand.raised.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(isBlocked ? Color.accessibleError : Color.accessibleWarning)
            }
            if let imageURLString = message.linkPreviewImageURL, let imageURL = URL(string: imageURLString),
               message.isOutgoing || loadsReceivedPreviews {
                let previewImage = LinkPreviewImage(url: imageURL)
                // A direct-image link (no page title to show) still gets a
                // tap-to-open affordance via this Link wrapper, matching the
                // titled case below.
                if message.linkPreviewTitle == nil, let urlString = message.linkPreviewURL, let url = URL(string: urlString) {
                    Link(destination: url) { previewImage }
                } else {
                    previewImage
                }
            }
            if let title = message.linkPreviewTitle, let urlString = message.linkPreviewURL, let url = URL(string: urlString) {
                Link(destination: url) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.caption.bold()).lineLimit(2)
                        Text(url.host ?? urlString).font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(6)
                    .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private func loadPhoto() async {
        guard photo == nil, let data = message.imageData else { return }
        // ~3x the 220pt display height keeps it sharp on Retina without
        // keeping a full-resolution bitmap per row.
        photo = await Task.detached(priority: .userInitiated) {
            Self.downsampledImage(from: data, maxPixelSize: 660)
        }.value
    }

    nonisolated private static func downsampledImage(from data: Data, maxPixelSize: Int) -> PlatformImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        #if canImport(UIKit)
        return PlatformImage(cgImage: cgImage)
        #else
        return PlatformImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #endif
    }

    private func refreshHighlightedText() {
        // Scrolling a bubble back into view re-ran the link detector and
        // mention regex although nothing had changed.
        guard highlightedSourceText != message.text else { return }
        highlightedSourceText = message.text
        cachedHighlightedText = makeHighlightedText(message.text)
        cachedLinkConcerns = LinkPreviewFetcher.firstURL(in: message.text).map { LinkSafety.concerns(for: $0) } ?? []
    }

    /// Compiled once — building an NSRegularExpression per bubble on every
    /// appear was measurable while scrolling long conversations.
    // Matches both "@Name" and the bracketed "@[Multi Word Name]" convention.
    private static let mentionRegex = try? NSRegularExpression(pattern: "@(?:\\[[^\\]]+\\]|\\w+)")
    // NSDataDetector is expensive to construct; build it once for all bubbles.
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private func makeHighlightedText(_ text: String) -> AttributedString {
        var attributed = AttributedString(text)
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        // Bold @mention spans.
        if let regex = Self.mentionRegex {
            for match in regex.matches(in: text, range: fullRange) {
                guard let range = Range(match.range, in: text),
                      let attrRange = Range(range, in: attributed) else { continue }
                attributed[attrRange].font = .body.bold()
            }
        }

        // Make URLs tappable. Text with a `.link` attribute opens the URL
        // directly from the rendered text without needing a separate button.
        if let detector = Self.linkDetector {
            for match in detector.matches(in: text, range: fullRange) {
                guard let url = match.url,
                      let range = Range(match.range, in: text),
                      let attrRange = Range(range, in: attributed) else { continue }
                attributed[attrRange].link = url
                attributed[attrRange].underlineStyle = .single
            }
        }

        return attributed
    }

    private static let bubbleShape = RoundedRectangle(cornerRadius: 18, style: .continuous)

    /// Time, then small outlined tags for signal, hops and repeats, inside
    /// the message box. Wraps onto further lines when a long relay path
    /// doesn't fit.
    private var metadataRow: some View {
        FlowLayout(spacing: 4) {
            if let snr = message.snr {
                tag {
                    Image(systemName: "cellularbars", variableValue: Self.signalLevel(snr: snr))
                        .foregroundStyle(TraceRoute.color(forSNR: snr))
                    Text("\(snr, specifier: "%.1f") dB")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("SNR \(snr, specifier: "%.1f") decibels")
            }
            if let pathLength = message.pathLength,
               let path = decodePathLen(pathLength) {
                let hops = path.hopCount
                tag {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                    Text(hops == 1 ? "1 hop" : "\(hops) hops")
                }
            }
            if message.isOutgoing && message.kind == .channel {
                tag {
                    Image(systemName: "arrow.triangle.2.circlepath")
                    Text("Observed repeats: \(message.heardRepeats)")
                }
                .foregroundStyle(onBubble(message.heardRepeats > 0 ? Color.accessibleSuccess : Color.secondary))
                // Use the full relay path (all hops, not just known contacts).
                if let hopsHex = message.pathHopsHex, !hopsHex.isEmpty {
                    let hexLength = min(max(observedRepeaterIDByteCount, 1), 4) * 2
                    let hops = hopsHex.split(separator: ",").map { String(String($0).prefix(hexLength)).uppercased() }
                    tag { Text("Relayed via \(hops.joined(separator: " → "))") }
                        .foregroundStyle(onBubble(Color.accessibleSuccess))
                } else if !observedRepeaterIDs.isEmpty {
                    tag { Text("Observed via \(observedRepeaterIDs.joined(separator: " · "))") }
                        .foregroundStyle(onBubble(Color.accessibleSuccess))
                }
            } else if message.heardRepeats > 0 {
                // Matches MeshCore One's own "⇄N" convention for how many
                // additional times this device heard the identical packet
                // relayed by another node (see PersistedMessage
                // .heardRepeats — never set for outgoing, only what we
                // received).
                tag { Text("⇄ \(message.heardRepeats)") }
                    .accessibilityLabel("Heard repeated \(message.heardRepeats) times")
            }
            // Channel messages normally show observed repeats instead (there
            // is no per-recipient ack), but a channel send that is still in
            // flight or never left the radio must say so too.
            if message.isOutgoing && message.deliveryStatus != .failed && (message.kind != .channel || message.deliveryStatus == .sending) {
                deliveryIndicator
            }
        }
        .font(.caption2)
        .foregroundStyle(secondaryInk)
    }

    /// A small outlined capsule for one detail in `metadataRow`.
    private func tag<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 3) { content() }
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay { Capsule().strokeBorder(.secondary.opacity(0.6), lineWidth: 0.75) }
            .background(message.isOutgoing ? AnyShapeStyle(.white.opacity(0.18)) : AnyShapeStyle(.clear), in: Capsule())
    }

    /// 0…1 for the signal-bars symbol: −10 dB or worse is empty, +10 dB or
    /// better is full.
    static func signalLevel(snr: Double) -> Double {
        min(max((snr + 10) / 20, 0), 1)
    }

    private var observedRepeaterIDs: [String] {
        let hexLength = min(max(observedRepeaterIDByteCount, 1), 4) * 2
        return message.observedRepeaterPublicKeys.map { String($0.prefix(hexLength)).uppercased() }
    }

    @ViewBuilder
    private func translationView(_ state: MessageTranslationStore.State) -> some View {
        switch state {
        case .translating:
            Label("Translating…", systemImage: "character.bubble")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .symbolEffect(.pulse)
        case let .translated(text):
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "character.bubble").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(text).font(.subheadline).italic()
                Button("Hide translation", systemImage: "xmark.circle.fill") {
                    MessageTranslationStore.shared.dismiss(message.id)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(8)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
        case let .failed(reason):
            Text(reason).font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var deliveryIndicator: some View {
        switch message.deliveryStatus {
        case .sending:
            Label("Sending", systemImage: "circle.dotted")
        case .sent:
            if message.kind == .channel {
                Label("Sent to node · relay unconfirmed", systemImage: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(onBubble(Color.accessibleWarning))
            } else {
                Label("Sent", systemImage: "checkmark")
            }
        case .acknowledged:
            Label("Recipient acknowledged", systemImage: "checkmark.circle.fill")
                .foregroundStyle(onBubble(Color.accessibleSuccess))
        case .failed:
            if message.kind == .direct, PeerMediaAnnouncement.parse(message.text, channelSender: false) != nil {
                Label("Announcement unconfirmed", systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(Color.accessibleError)
            } else if let onRetry {
                Button(action: onRetry) {
                    Label("Send failed · Tap to resend", systemImage: "exclamationmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accessibleError)
                .accessibilityHint("Sends this message again")
            } else {
                Label("Send failed", systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(Color.accessibleError)
            }
        case .notApplicable: EmptyView()
        }
    }
}

/// Link-preview image loaded through LinkPreviewFetcher (public HTTPS only,
/// ephemeral session, 3 MB cap) and downsampled off the main actor, instead
/// of AsyncImage, which uses the shared cookie-carrying session and has no
/// size limit.
private struct LinkPreviewImage: View {
    let url: URL
    @State private var image: PlatformImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                #if canImport(UIKit)
                Image(uiImage: image).resizable().scaledToFit()
                #elseif canImport(AppKit)
                Image(nsImage: image).resizable().scaledToFit()
                #endif
            } else if failed {
                Image(systemName: "photo").accessibilityLabel("Preview unavailable")
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: 220)
        .frame(height: 160)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: url) {
            image = nil
            failed = false
            guard let data = await LinkPreviewFetcher.fetchImageData(url) else {
                guard !Task.isCancelled else { return }
                failed = true
                return
            }
            let decoded = await Task.detached(priority: .utility) { Self.downsample(data) }.value
            guard !Task.isCancelled else { return }
            if let decoded { image = decoded } else { failed = true }
        }
    }

    private nonisolated static func downsample(_ data: Data) -> PlatformImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 800
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        #if canImport(UIKit)
        return UIImage(cgImage: cgImage)
        #elseif canImport(AppKit)
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #endif
    }
}
