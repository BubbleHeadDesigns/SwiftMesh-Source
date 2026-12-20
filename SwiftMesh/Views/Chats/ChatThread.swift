//
//  ChatThread.swift
//  SwiftMesh
//

import Foundation

enum ChatThread {
    case direct(contact: PersistedContact?, peerHex: String)
    case room(contact: PersistedContact, roomHex: String)
    case channel(PersistedChannel)

    var threadID: String {
        switch self {
        case let .direct(_, peerHex): "direct:\(peerHex)"
        case let .room(_, roomHex): "room:\(roomHex)"
        case let .channel(channel): "channel:\(channel.index)"
        }
    }

    var title: String {
        switch self {
        case let .direct(contact, peerHex): contact?.advertisedName ?? String(peerHex.prefix(8))
        case let .room(contact, _): contact.advertisedName
        case let .channel(channel): channel.name
        }
    }
}
