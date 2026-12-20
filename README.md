# SwiftMesh

**Made by BubbleHead Designs** · Version 1.0.2 · Build 40 · Source revision 3

SwiftMesh is a native MeshCore client for iPhone, iPad and Mac, with a companion app for Apple Watch. Connect a MeshCore radio to exchange messages, see which repeaters carried traffic and compare routes from places you operate.

## Choose how to get started

| I want to… | Start here |
| --- | --- |
| Use a radio | Connect a companion running compatible MeshCore firmware. Open the in-app user guide in Settings for setup and operating instructions. |
| Explore without a radio | Build a [developer copy](BUILDING.md) and try the [Debug simulation](TESTING.md#try-the-simulation). |
| Check what leaves my device | Read [Privacy and data flows](PRIVACY.md), including online terrain analysis and MQTT packet uploads. |
| Review the implementation | Follow a message through the [architecture guide](ARCHITECTURE.md). |
| Report a security problem | Use the [private reporting instructions](SECURITY.md). |

| Platform | Minimum OS | Radio connection |
| --- | --- | --- |
| iPhone and iPad | iOS or iPadOS 18 | Bluetooth LE or a compatible Wi-Fi companion |
| Mac | macOS 15 | Bluetooth LE, Wi-Fi or USB serial |
| Apple Watch | watchOS 11 | Through the paired iPhone |

## What you can do

- **Chat.** Follow channels, send direct messages, read room posts and return to unread messages. Use quoted replies and reactions with compatible peers.
- **Inspect traffic.** Review received packets, signal readings and saved paths. A zero-hop path can be a valid direct connection. A drawn route can include inferred locations.
- **Map coverage.** Follow live traffic, prepare offline maps and record which nearby nodes answer during a drive. Online terrain analysis sends coordinates to an external service.
- **Share media.** Exchange short voice clips and photos with compatible peers. Read the [media limitations](SECURITY.md#messages-and-media) before sharing sensitive material.
- **Move your data.** Export a password-protected app backup. Restore replaces local data. The backup includes channel keys and excludes the radio's identity key.
- **Connect other tools.** Optional MQTT, TAK and Mac automation features have different permissions and data flows. Enable only the connections you need.

Radio delivery depends on the companion, firmware, coverage and destination. The Watch relies on the phone. A queued request does not confirm delivery.

## Get help

For general questions, email [support@bubbleheaddesigns.com](mailto:support@bubbleheaddesigns.com). For security issues, follow [the private reporting process](SECURITY.md). Keep real messages, coordinates, keys and unredacted logs out of public reports.

## About this source

[Find the source for your version](SOURCES.md) and verify the download.

This snapshot covers [1.0.2 build 40](CHANGELOG.md). See [release provenance](RELEASE_PROVENANCE.md) for the build comparison, source preparation changes and limits of validation. [Contributing](CONTRIBUTING.md) describes how to report problems and prepare a patch.

Copyright © 2026 BubbleHead Designs. SwiftMesh is independently developed with assistance from Claude and OpenAI Codex.

The original SwiftMesh code in this distribution is licensed under [GNU GPL version 3 only](LICENSE) (`GPL-3.0-only`), without warranty to the extent permitted by law. You may use, study, modify and redistribute it under those terms. See [third-party notices](THIRD_PARTY_NOTICES.md) for component terms and [branding](TRADEMARKS.md) for attribution and fork guidance.
