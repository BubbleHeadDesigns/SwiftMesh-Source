//
//  ConversationAvatar.swift
//  SwiftMesh
//
//  The round picture for a conversation, shared by the chat list and the
//  chat's own title bar: the contact's avatar for direct chats and rooms;
//  for a channel, its glyph on a gradient in a colour picked from its name
//  (Public is always green), so every channel is recognisable at a glance.
//  A small badge on the corner says which kind of conversation it is.
//

import SwiftUI
import MeshCore

struct ConversationAvatar: View {
    enum Kind {
        case direct(PersistedContact?)
        case room(PersistedContact)
        case channel(name: String)
    }

    let kind: Kind
    var size: CGFloat = 52
    var showsKindBadge = true

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            picture
                .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1))
                .shadow(color: tint.opacity(0.35), radius: size * 0.08, y: size * 0.04)
            if showsKindBadge, let badge {
                Image(systemName: badge)
                    .font(.system(size: size * 0.2, weight: .heavy))
                    .foregroundStyle(tint)
                    .frame(width: size * 0.38, height: size * 0.38)
                    .background(.white, in: Circle())
                    .overlay(Circle().strokeBorder(.background, lineWidth: 2))
                    .offset(x: size * 0.04, y: size * 0.04)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var picture: some View {
        switch kind {
        case let .direct(contact?):
            NodeAvatar(contact: contact, size: size)
        case let .room(contact):
            NodeAvatar(contact: contact, size: size)
        case .direct(nil):
            glyphCircle("person.fill")
        case let .channel(name):
            glyphCircle(Self.isPublic(name) ? "globe" : "number")
        }
    }

    private func glyphCircle(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [tint.opacity(0.7), tint], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: Circle()
            )
    }

    /// Rooms carry a corner badge, as their picture is the room server's
    /// own avatar and would otherwise look like a direct chat.
    private var badge: String? {
        if case .room = kind { return "person.3.fill" }
        return nil
    }

    /// The conversation's own colour, used for the badge, glow and (for
    /// channels) the whole circle.
    var tint: Color {
        switch kind {
        case let .channel(name): Self.channelColor(for: name)
        case let .room(contact): Self.contactColor(contact, type: .room)
        case let .direct(contact): contact.map { Self.contactColor($0, type: .chat) } ?? .indigo
        }
    }

    private static func contactColor(_ contact: PersistedContact, type: ContactType) -> Color {
        contact.avatarColorHex.flatMap(Color.init(hexRGB:)) ?? NodeTypeColors.color(for: type)
    }

    static func isPublic(_ name: String) -> Bool {
        name.caseInsensitiveCompare("Public") == .orderedSame
    }

    /// Green for Public, otherwise a palette shade picked from the name.
    static func channelColor(for name: String) -> Color {
        isPublic(name) ? .green : InitialsAvatar.color(for: name)
    }
}

extension ConversationAvatar.Kind {
    init(_ thread: ChatThread) {
        switch thread {
        case let .direct(contact, _): self = .direct(contact)
        case let .room(contact, _): self = .room(contact)
        case let .channel(channel): self = .channel(name: channel.name)
        }
    }
}
