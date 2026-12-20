//
//  SwiftMeshWatchApp.swift
//  SwiftMeshWatch
//

import SwiftUI

@main
struct SwiftMeshWatchApp: App {
    @State private var client = WatchConnectivityClient.shared
    @State private var location = WatchLocation()
    @State private var navigation = WatchNavigation.shared

    var body: some Scene {
        WindowGroup {
            // Vertical pages, the watchOS convention: turn the Digital Crown
            // (or swipe) between Chats, Nodes, Status and SOS. SOS is last
            // so it's never one accidental scroll away from the chat list.
            TabView(selection: $navigation.page) {
                ChatListView().tag(WatchNavigation.Page.chats)
                NodesView().tag(WatchNavigation.Page.nodes)
                StatusView().tag(WatchNavigation.Page.status)
                SOSView().tag(WatchNavigation.Page.sos)
            }
            .tabViewStyle(.verticalPage)
            .environment(client)
            .environment(location)
            .task { client.activate() }
        }
    }
}
