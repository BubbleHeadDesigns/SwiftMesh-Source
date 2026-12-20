//
//  RoomAnnouncement.swift
//  SwiftMesh
//
//  Room server firmware 1.18 can post messages under its own identity
//  (`room.post <message>` on the server; MeshCore PR #2688). Clients receive
//  them through the normal room post path, with the room's own key as the
//  author, so the author prefix is the only thing that tells them apart from
//  a member's post.
//

import Foundation

enum RoomAnnouncement {
    /// Whether a room post with `authorPrefixHex` was written by the room
    /// server itself (`roomKeyHex` is the room's full public key).
    static func isAnnouncement(authorPrefixHex: String?, roomKeyHex: String?) -> Bool {
        guard let author = authorPrefixHex?.lowercased(), !author.isEmpty,
              let room = roomKeyHex?.lowercased(), !room.isEmpty else { return false }
        return room.hasPrefix(author)
    }
}

extension PersistedMessage {
    /// A post the room server wrote itself rather than one of its members.
    var isRoomAnnouncement: Bool {
        kind == .room && !isOutgoing
            && RoomAnnouncement.isAnnouncement(authorPrefixHex: roomAuthorPrefixHex, roomKeyHex: peerPublicKeyHex)
    }
}
