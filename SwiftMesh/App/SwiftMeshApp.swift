//
//  SwiftMeshApp.swift
//  SwiftMesh
//
//  App entry point. Owns the SwiftData container and the single `DeviceHub`
//  for the process, hands both to the root view via the environment.
//

import SwiftUI
import SwiftData

/// Lightweight device-side startup checkpoints shown in Xcode's console.
/// Keeping this in the app entry source avoids requiring a regenerated Xcode
/// project merely to add a diagnostic helper.
private enum StartupDiagnostics {
    static func mark(_ stage: String, since startedAt: Date) {
        let milliseconds = Int(Date().timeIntervalSince(startedAt) * 1_000)
        print("SwiftMesh startup: \(stage) in \(milliseconds) ms")
    }
}

/// Observe the aggregate app phase so multiple windows cannot each poll
/// the radio. Temporary inactivity (Control Center, prompts) is not a sleep.
struct BackgroundReturn {
    private var pending = false

    mutating func observe(_ phase: ScenePhase) -> Bool {
        if phase == .background { pending = true }
        guard phase == .active, pending else { return false }
        pending = false
        return true
    }
}

@main
struct SwiftMeshApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var backgroundReturn = BackgroundReturn()
    @State private var modelContainer: ModelContainer? = nil
    @State private var hub: DeviceHub? = nil
    @State private var mqttBridge: MQTTBridgeService? = nil
    @State private var takGateway: TAKGatewayService? = nil
    @State private var meshCoreUplink: MeshCoreUplinkService? = nil

    #if DEBUG
    private static let simulationOnly = ProcessInfo.processInfo.arguments.contains("-SimulatedMesh")
    #endif

    init() {
        #if DEBUG
        if Self.simulationOnly { return }
        #endif
        // Must happen during launch, before any scene or async store open:
        // see BLECentral.shared.
        _ = BLECentral.shared
    }
    #if os(macOS)
    @State private var localAPIServer: LocalAPIServer? = nil
    #endif

    var body: some Scene {
        WindowGroup {
            Group {
                if let modelContainer, let hub, let mqttBridge, let takGateway {
                    RootView()
                        .environment(hub)
                        .modelContainer(modelContainer)
                        .task {
                            await Task.yield()
                            let launchStartedAt = Date()
                            await hub.launch()
                            StartupDiagnostics.mark("launch task scheduled reconnects", since: launchStartedAt)
                            mqttBridge.applySettingsChanged()
                            takGateway.applySettingsChanged()
                            meshCoreUplink?.applySettingsChanged()
                            #if os(macOS)
                            localAPIServer?.applySettingsChanged()
                            #endif
                            #if os(iOS)
                            WatchConnectivityService.shared.activate(hub: hub, modelContext: modelContainer.mainContext)
                            #endif
                        }
                } else {
                    #if DEBUG
                    if Self.simulationOnly {
                        NavigationStack { SimulatedMeshView() }
                    } else {
                        SwiftMeshLaunchView()
                    }
                    #else
                    SwiftMeshLaunchView()
                    #endif
                }
            }
            .task {
                #if DEBUG
                guard !Self.simulationOnly else { return }
                #endif
                guard modelContainer == nil else { return }
                // Present the launch surface before opening or migrating the
                // SwiftData store, which can take noticeable time on a phone
                // with substantial retained mesh history.
                let launchStartedAt = Date()
                // Opening or migrating a retained SwiftData store can take
                // long enough to block the first interactive frame on a
                // device with substantial mesh history. ModelContainer is
                // Sendable; create it off the UI actor, then construct the
                // actor-bound ModelContext and DeviceHub only after returning.
                let container = await Task.detached(priority: .userInitiated) {
                    AppModelContainer.make()
                }.value
                modelContainer = container
                StartupDiagnostics.mark("SwiftData store opened", since: launchStartedAt)
                // .mainContext, not a separately-constructed ModelContext(container)
                // — a freshly-constructed context never sees changes committed
                // through another context without an explicit refresh/merge,
                // which SwiftData does not do automatically between independent
                // contexts on the same container. DeviceHub's context lives for
                // the entire app session (handed to every DeviceServices it
                // creates), so any row it had already fetched once could keep
                // serving stale field values for that whole session even after
                // the SwiftUI side (which reads .mainContext via the environment)
                // committed a change — confirmed live: a channel's mute setting,
                // changed through the UI, had no effect on MessagingCenter's own
                // notification gating once that channel's row was already
                // cached, and only a full relaunch (a fresh context) picked it
                // back up. Sharing .mainContext everywhere means a UI edit and a
                // service's read are always looking at the exact same objects.
                let newHub = DeviceHub(modelContext: container.mainContext)
                hub = newHub
                mqttBridge = MQTTBridgeService(hub: newHub, modelContext: container.mainContext)
                takGateway = TAKGatewayService(hub: newHub, modelContext: container.mainContext)
                meshCoreUplink = MeshCoreUplinkService(hub: newHub)
                #if os(macOS)
                localAPIServer = LocalAPIServer(hub: newHub, modelContext: container.mainContext)
                #endif
                StartupDiagnostics.mark("Device hub created", since: launchStartedAt)
            }
        }
        .onChange(of: phase, initial: true) { _, next in
            if backgroundReturn.observe(next) { hub?.resumeAfterBackground() }
        }
        #if os(macOS)
        .commands { SwiftMeshCommands() }
        // Always open the main window at launch, even when the app last quit
        // with it closed. Everything (store, radios, MQTT, Local API) starts
        // from this window's task, so a launch with no window started nothing.
        .defaultLaunchBehavior(.presented)
        #endif

        #if os(macOS)
        // SwiftMesh > Settings… (⌘,), a window of its own as on every Mac
        // app, instead of the iPhone sheet.
        Settings {
            if let modelContainer, let hub {
                AppSettingsView()
                    .environment(hub)
                    .modelContainer(modelContainer)
            } else {
                ProgressView()
                    .frame(width: 320, height: 200)
            }
        }
        #endif
    }
}

private struct SwiftMeshLaunchView: View {
    var body: some View {
        ZStack {
            Color("LaunchBackground").ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 42, weight: .medium))
                Text("SwiftMesh")
                    .font(.system(.title2, design: .rounded).weight(.semibold))
                ProgressView()
            }
            .foregroundStyle(.white)
        }
    }
}

/// Builds the SwiftData container, storing it under
/// `NSFileProtectionCompleteUntilFirstUserAuthentication` where the platform
/// supports file protection (iOS/iPadOS; enforced by the device passcode).
/// This is SwiftMesh's "local DB encryption": SwiftData has no field-level
/// encryption, so at-rest protection comes from the file system instead. On
/// macOS this is a no-op — protection there is FileVault, which is a
/// whole-disk setting outside the app's control.
///
/// Deliberately NOT `.complete`: that class makes the file completely
/// inaccessible the instant the screen locks — not just to other processes,
/// to this app's own already-running one. Confirmed live as the actual cause
/// of the "channel alerts show a number instead of the name" bug: a channel
/// message arriving (and its notification being built) while the phone was
/// locked needed to read `PersistedChannel` at that exact moment, got
/// `NSSQLiteErrorDomain` code 23 ("authorization denied") from the now-
/// unreadable store, found zero channels, and fell back to "Channel N" —
/// regardless of what was actually synced. The message itself couldn't even
/// save to disk until the next unlock. `.completeUntilFirstUserAuthentication`
/// keeps the same at-rest encryption (unreadable before the first unlock
/// after a reboot) while staying accessible to a running process once the
/// device has been unlocked at least once, which background BLE/notification
/// handling needs.
enum AppModelContainer {
    /// True when the on-disk store couldn't be opened and this process is
    /// running on a throwaway in-memory store. Messages pulled off the radio
    /// in that state would be lost when the app quits (the radio deletes
    /// them once delivered), so MessagingCenter leaves them queued on the
    /// device, and RootView shows a warning.
    static var isUsingInMemoryFallback: Bool { inMemoryFallback.value ?? false }
    private static let inMemoryFallback = LockedValue<Bool>(false)

    /// Confirmed live via multiple TestFlight crash reports (both the old
    /// and current bundle IDs, spanning several days): opening the on-disk
    /// store can fail intermittently — most likely a transient SQLite
    /// WAL-recovery window right after an earlier force-kill (this app has
    /// also been observed getting killed by the OS's background CPU
    /// watchdog) rather than a permanent schema problem, since the exact
    /// same device goes on to open the store successfully on other
    /// launches. The old code swallowed the real error with `try?` and
    /// called `fatalError()` unconditionally on any failure, permanently
    /// crash-looping the app until someone reinstalled it. Now retries a
    /// couple of times first, and if the on-disk store still won't open,
    /// falls back to an in-memory store so the app at least launches —
    /// degraded (that session's history won't be there) beats bricked.
    static func make() -> ModelContainer {
        let openedAt = Date()
        let schema = Schema([
            DeviceProfile.self,
            PersistedContact.self,
            PersistedMessage.self,
            MessageReaction.self,
            PersistedChannel.self,
            ChannelSenderFilter.self,
            ChannelSenderWatch.self,
            MutedPeer.self,
            ConversationFlag.self,
            ScheduledMessage.self,
            MECPIncident.self,
            PersistedRxLogEntry.self,
            MapWaypoint.self,
            LocationTrackPoint.self,
            HeatmapSample.self,
            ContactGroup.self,
            TelemetrySample.self,
        ])
        let configuration = ModelConfiguration(schema: schema)

        var lastError: Error?
        for attempt in 1...3 {
            do {
                let container = try ModelContainer(for: schema, configurations: [configuration])
                StartupDiagnostics.mark("SwiftData migration and open (attempt \(attempt))", since: openedAt)
                #if os(iOS)
                // SQLite keeps the store in WAL mode by default, so the
                // actual working data can live in the "-wal"/"-shm" sidecar
                // files rather than (or in addition to) the main file —
                // downgrading protection on just the main path while leaving
                // those siblings at whatever stricter class they already
                // had would still fail to open while locked.
                let storeURL = configuration.url
                for path in [storeURL.path, storeURL.path + "-wal", storeURL.path + "-shm"]
                where FileManager.default.fileExists(atPath: path) {
                    try? FileManager.default.setAttributes(
                        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                        ofItemAtPath: path
                    )
                }
                #endif
                return container
            } catch {
                lastError = error
                print("SwiftMesh startup: ModelContainer open attempt \(attempt) failed: \(error)")
                if attempt < 3 {
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
        }

        print("SwiftMesh startup: on-disk ModelContainer unrecoverable after 3 attempts (\(lastError.map { "\($0)" } ?? "unknown error")) — falling back to an in-memory store")
        let inMemoryConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        guard let fallback = try? ModelContainer(for: schema, configurations: [inMemoryConfiguration]) else {
            fatalError("Failed to create even an in-memory SwiftData ModelContainer")
        }
        inMemoryFallback.value = true
        return fallback
    }
}
