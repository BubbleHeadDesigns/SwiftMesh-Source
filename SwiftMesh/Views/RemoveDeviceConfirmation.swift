//
//  RemoveDeviceConfirmation.swift
//  SwiftMesh
//
//  Remove Device deletes everything SwiftMesh stored for that node: its
//  messages, contacts, channels, muted people, waypoints and location
//  track (DeviceHub.remove). It used to happen on a single tap or swipe,
//  from three places. Every entry point now sets `pending` and this asks
//  first.
//

import SwiftUI

private struct RemoveDeviceConfirmation: ViewModifier {
    @Binding var pending: DeviceConnection?
    @Environment(DeviceHub.self) private var hub

    func body(content: Content) -> some View {
        content.confirmationDialog(
            Text("Remove \(pending?.displayName ?? "")?"),
            isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } }
            ),
            titleVisibility: .visible,
            presenting: pending
        ) { connection in
            Button("Remove Device", role: .destructive) {
                hub.remove(connection)
                pending = nil
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: { _ in
            Text("SwiftMesh deletes this device's messages, contacts and channels. Nothing on the node itself changes, and you can add it again later, but deleted messages can't be recovered.")
        }
    }
}

extension View {
    /// Asks before removing `pending` (set it to start).
    func removeDeviceConfirmation(_ pending: Binding<DeviceConnection?>) -> some View {
        modifier(RemoveDeviceConfirmation(pending: pending))
    }
}
