//
//  ChannelLocalCleanup.swift
//  SwiftMesh
//
//  Forgets everything SwiftMesh keeps locally for a channel slot after the
//  slot is cleared on the device. Both delete paths (Chats list and Manage
//  Channels) use this; Manage Channels used to delete only the channel row,
//  and because the firmware reuses slot indices, a new channel created in
//  the same slot inherited the old channel's history, pin/archive state and
//  sender filters.
//

import Foundation
import SwiftData

@MainActor
enum ChannelLocalCleanup {
    static func forget(_ channel: PersistedChannel, in context: ModelContext) {
        let profileID = channel.deviceProfileID
        let index: UInt8? = channel.index
        let channelKind = MessageKind.channel.rawValue
        let threadID = "channel:\(channel.index)"

        let messages = FetchDescriptor<PersistedMessage>(predicate: #Predicate {
            $0.deviceProfileID == profileID && $0.kindRawValue == channelKind && $0.channelIndex == index
        })
        for message in (try? context.fetch(messages)) ?? [] {
            message.isDeletedLocally = true
        }

        let flags = FetchDescriptor<ConversationFlag>(predicate: #Predicate {
            $0.deviceProfileID == profileID && $0.threadID == threadID
        })
        for flag in (try? context.fetch(flags)) ?? [] {
            context.delete(flag)
        }

        let slot = channel.index
        let filters = FetchDescriptor<ChannelSenderFilter>(predicate: #Predicate {
            $0.deviceProfileID == profileID && $0.channelIndex == slot
        })
        for filter in (try? context.fetch(filters)) ?? [] {
            context.delete(filter)
        }

        context.delete(channel)
        try? context.save()
    }
}
