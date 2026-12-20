//
//  HapticsPlayer.swift
//  SwiftMesh
//
//  Haptics / sounds (Must), gated by an @AppStorage toggle. iOS only —
//  macOS has no equivalent haptic API for a general app (only trackpad
//  force-touch APIs tied to specific gesture contexts), so this is a no-op
//  there.
//

import Foundation
#if os(iOS)
import UIKit
#endif

/// UIFeedbackGenerator subclasses are main-actor isolated; every call site
/// (MessagingCenter, SwiftUI view actions) is already on the main actor, so
/// isolating this type here just makes that explicit instead of hitting a
/// synchronous-nonisolated-context error at each generator call below.
@MainActor
enum HapticsPlayer {
    private static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "hapticsEnabled") == nil || UserDefaults.standard.bool(forKey: "hapticsEnabled")
    }

    static func messageSent() {
        #if os(iOS)
        guard isEnabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    static func messageReceived() {
        #if os(iOS)
        guard isEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }

    static func failure() {
        #if os(iOS)
        guard isEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }
}
