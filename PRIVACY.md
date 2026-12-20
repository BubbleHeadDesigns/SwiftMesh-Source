# Privacy and data flows in SwiftMesh 1.0.2

This guide describes build 40's implementation. It covers the app, companion radio, paired Watch and optional services. A radio message can reach its destination without an internet connection. Other features can still make network requests.

## What remains on your devices

| Data | Where to look | What to consider |
| --- | --- | --- |
| Device profiles, contacts, channel secrets, messages and related records | [SwiftData container](SwiftMesh/App/SwiftMeshApp.swift) | The app needs readable records to show conversations. On iOS and iPadOS the database uses file protection until the first unlock after restart. It can remain accessible to the running app after the screen locks again. On Mac, review FileVault and account access. |
| Repeater passwords and selected integration credentials | [Keychain helper](SwiftMesh/Support/SecureKeychain.swift) | Credentials and conversation history have different storage rules. |
| Route origins | [Route history](SwiftMesh/Services/RouteHistory.swift) | Saving origins is per radio. Turning it off leaves existing entries. Clear that radio's history to remove saved origins. They are separate from portable app backups. |
| Coverage samples and diagnostics | [Wardriving](SwiftMesh/Services/WardriveService.swift) and [logs](SwiftMesh/Services/PersistentLogStore.swift) | Coverage records can reveal a journey. Clearing a chat does not clear every log or exported copy. |
| Widget and Watch content | [Widget snapshot](SwiftMesh/Widgets/WidgetSnapshot.swift) and [Watch cache](SwiftMeshWatch/WatchCache.swift) | Shared snapshots can include preview text. The Watch keeps a recent chat list and messages in JSON cache files that the system can purge. |

## Backups and exports

Choose **Settings → Data Management → Export App Backup**. Use a unique password of at least 12 characters. Keep it separately. SwiftMesh cannot recover a forgotten password.

New exports protect the [backup contents](SwiftMesh/Services/AppBackupService.swift) with a [password-based encrypted envelope](SwiftMesh/Services/BackupEnvelope.swift). They include saved devices, contacts, channel keys, messages, reactions and selected preferences. They exclude the node identity key, repeater administrator passwords and firmware settings. Legacy files may be readable without a password.

**Restore App Backup** replaces local data after review and confirmation. Save a separate current backup first. Selecting a cloud-backed folder moves the file through that provider. This release does not implement automatic SwiftMesh history synchronization across devices. Conversation exports, reports and screenshots do not inherit the app backup password.

## When information leaves the device

| Feature | Recipient and information |
| --- | --- |
| Messaging, position sharing and discovery | The companion exchanges traffic with other radios. Recipients can retain messages, positions and contact information. A discovery request also generates radio traffic. |
| Maps and offline regions | Map and tile services receive requests for the areas viewed or downloaded. Custom sources use the provider you choose. The optional [MeshCore directory](SwiftMesh/Map/MeshCoreMapDirectory.swift) fetches public node data. |
| Analyze Online | [Terrain lookup](SwiftMesh/Map/LineOfSightCalculator.swift) sends precise coordinates along the path, including both endpoints, to Open-Meteo. The [build 40 disclosure](SwiftMesh/Views/Map/LineOfSightView.swift) warns of server logs retained up to 90 days. Skip this action to avoid that request. |
| Link previews | If received previews are enabled, [the viewing device](SwiftMesh/Services/LinkPreviewFetcher.swift) may contact the linked site and image host. Those servers can observe a network address and access time. |
| MQTT status bridge | [The configured broker](SwiftMesh/Services/MQTTBridgeService.swift) can receive radio connection state, battery and unread counts. |
| MeshCore MQTT Network | The [observer uplink](SwiftMesh/Services/MeshCoreUplinkService.swift) can publish received packet data, reception details and the node's public identity. A public broker can expose these to other people. This setting has a wider scope than the status bridge. |
| Mesh-wide traffic | The [feed](SwiftMesh/Services/MeshWideTrafficService.swift) subscribes to regional broker topics. The broker sees the connection and subscription. Prefer TLS where available. |
| TAK Gateway | [The gateway](SwiftMesh/Services/TAKGatewayService.swift) can relay real incident reports to a network or server. Position relay is a separate option that can include contacts' last-known positions and your own. |
| Mac Local API | [HTTP clients](SwiftMesh/Services/LocalAPIServer.swift) with an access token can request data and initiate messages. LAN access expands who can reach the listener. See [Security](SECURITY.md). |
| Problem reports | An email you send can include hardware and software versions, connected node details and a diagnostic attachment. Review and redact before sending. |

On supported devices, [message translation](SwiftMesh/Services/MessageTranslationService.swift) uses local Apple Foundation Models. Review generated text before relying on it. External providers set their own logging policies. Removing a local record cannot recall a transmitted message or delete a provider's copy.
