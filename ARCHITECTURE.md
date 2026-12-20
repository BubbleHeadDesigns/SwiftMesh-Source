# How SwiftMesh moves a message

The iPhone, iPad or Mac runs the client. The companion radio runs MeshCore firmware and handles the radio link. SwiftMesh keeps multiple device profiles and uses one active companion at a time.

```mermaid
flowchart LR
    R[Companion radio] <--> T[BLE, Wi-Fi or Mac serial]
    T <--> S[MeshCore session]
    S <--> D[Per-device services]
    D <--> M[Local records]
    D <--> U[SwiftUI views]
    U <--> W[Watch via iPhone]
    D --> P[Widget snapshot]
```

The diagram shows the principal paths. The [integration guide](PRIVACY.md#when-information-leaves-the-device) covers optional network services separately.

## Follow an incoming message

1. [SwiftMeshApp](SwiftMesh/App/SwiftMeshApp.swift) prepares the local model container and launches [DeviceHub](SwiftMesh/Session/DeviceHub.swift). The hub owns saved profiles, connections and per-device services.
2. [DeviceConnection](SwiftMesh/Session/DeviceConnection.swift) builds a transport and a [MeshCoreSession](Packages/MeshCore/Sources/MeshCore/Session/MeshCoreSession.swift). Transports include [BLE](SwiftMesh/Transport/BLETransport.swift), [Wi-Fi](Packages/MeshCore/Sources/MeshCore/Transport/WiFiTransport.swift) and [Mac serial](SwiftMesh/Transport/SerialTransport.swift).
3. The session interprets companion frames and exposes events. [DeviceServices](SwiftMesh/Session/DeviceServices.swift) attaches messaging, contacts, channel handling and diagnostics to that session.
4. [MessagingCenter](SwiftMesh/Services/MessagingCenter.swift) handles incoming messages and persistence. [PersistedMessage](SwiftMesh/Models/PersistedMessage.swift) represents local history. Review [UnreadCounter](SwiftMesh/Support/UnreadCounter.swift) alongside [ChatDetailView](SwiftMesh/Views/Chats/ChatDetailView.swift) when changing read state.
5. [NotificationManager](SwiftMesh/Services/NotificationManager.swift) handles notifications. [WidgetSnapshot](SwiftMesh/Widgets/WidgetSnapshot.swift) defines a compact shared representation. The Watch uses [WatchConnectivity](SwiftMesh/Services/WatchConnectivityService.swift) through the iPhone and keeps a [local cache](SwiftMeshWatch/WatchCache.swift).

On a recoverable disconnect, the connection can create a fresh transport and session after a capped backoff. Services must attach to the new session. iOS scheduling, radio range, permissions and an explicit disconnect all affect whether and when communication resumes. Test state transitions independently from over-the-air delivery.

## Read a route correctly

| Observation | Interpretation |
| --- | --- |
| A saved route has zero hops | Direct reachability can require no repeater. Flood routing is a separate state. |
| A path is selected in a list | The radio can still be using a different path. [A probe](SwiftMesh/Services/RouteProbe.swift) does not switch to the highlighted route. |
| Restore reports success | [RouteRestore](SwiftMesh/Services/RouteRestore.swift) checks compatibility and compares the stored path. An already-active path needs no write. |
| Restore cannot verify a write | The stored route is uncertain. Refresh it before assuming the previous or selected route is active. |
| The traffic animation skips a hop | [Local live traffic](SwiftMesh/Map/LiveTraffic.swift) can omit missing or ambiguous locations. It excludes direct-routed packets whose path describes the remaining route. |

[RouteObservation](SwiftMesh/Services/RouteObservation.swift) separates send-time evidence from later state. [RouteHistory](SwiftMesh/Services/RouteHistory.swift) stores observations separately from the app backup. When troubleshooting a badge or path, capture the selected profile, active route, operation and observed reply in that order.

## Where to make changes

| Area | Start with | Regression coverage |
| --- | --- | --- |
| Connection lifecycle | [DeviceConnection](SwiftMesh/Session/DeviceConnection.swift) | [State tests](SwiftMeshTests/DeviceConnectionStateTests.swift) |
| Chat read state | [UnreadCounter](SwiftMesh/Support/UnreadCounter.swift) | [Unread tests](SwiftMeshTests/UnreadCounterTests.swift) |
| Paths and recovery | [RouteHistory](SwiftMesh/Services/RouteHistory.swift) | [Route tests](SwiftMeshTests/RouteHistoryTests.swift) |
| Backup and restore | [AppBackupService](SwiftMesh/Services/AppBackupService.swift) | [Backup tests](SwiftMeshTests/BackupEnvelopeTests.swift) |
| Voice clips | [CVoice adapter](Packages/Codec2/Sources/CVoice/CVoice.c) | [Voice tests](SwiftMeshTests/PeerVoiceTests.swift) |
| Packet visualization | [LiveTraffic](SwiftMesh/Map/LiveTraffic.swift) | [Traffic tests](SwiftMeshTests/LiveTrafficTests.swift) |

Use [project.yml](project.yml) to change targets. XcodeGen recreates the Xcode project. The [build guide](BUILDING.md) covers independent identifiers, signing and Codec2 replacement.
