//
//  WidgetActionIntents.swift
//  SwiftMesh
//
//  Compiled into both the SwiftMesh app and the SwiftMeshWidgets extension
//  (see project.yml) — Button(intent:) on a Home Screen widget requires the
//  concrete AppIntent type to exist in the widget extension's own module,
//  but its actual work (a live BLE send) can only run in the main app.
//  openAppWhenRun = true guarantees perform() executes in the foregrounded
//  main app process, not the widget extension, so this deliberately avoids
//  depending on DeviceHub/MeshCore/SwiftData (none of which are part of
//  the widget extension target) — it just posts a notification the main
//  app is already listening for (see RootView.swift), the same
//  cross-process-safe pattern SendMeshAdvertisementIntent itself can't use
//  here since that intent's own file pulls in DeviceHub directly.
//

import Foundation
#if canImport(AppIntents)
import AppIntents

struct WidgetSendAdvertisementIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Mesh Advertisement"
    static let description = IntentDescription("Broadcasts an advertisement through the connected SwiftMesh companion.")
    static var openAppWhenRun: Bool { true }

    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .swiftMeshWidgetSendAdvertisement, object: nil)
        return .result()
    }
}
#endif

extension Notification.Name {
    static let swiftMeshWidgetSendAdvertisement = Notification.Name("dev.swiftmesh.widgetSendAdvertisement")
}
