# MeshCore package comparison

SwiftMesh 1.0.2 build 40 compared with the [original Swift package](https://github.com/Avi0n/MeshCoreOne/tree/e94c498d256f60531a4181472cc97b560f5221e0/MeshCore). Inventory prepared 2026-12-20. The comparison covers the package as used in the release, before adding this inventory and the companion license notice. See [VENDORED.md](VENDORED.md) for selected patch explanations. The [upstream MIT text](LICENSE) is unchanged.

## Modified upstream files (33)

- `Sources/MeshCore/Events/ContactPayloads.swift`
- `Sources/MeshCore/Events/EventDispatcher.swift`
- `Sources/MeshCore/Events/MeshEvent.swift`
- `Sources/MeshCore/Events/MessagingPayloads.swift`
- `Sources/MeshCore/Events/RemoteAdminPayloads.swift`
- `Sources/MeshCore/LPP/LPPDecoder.swift`
- `Sources/MeshCore/Models/ContactTypes.swift`
- `Sources/MeshCore/Protocol/DataExtensions.swift`
- `Sources/MeshCore/Protocol/ErrorCode.swift`
- `Sources/MeshCore/Protocol/NeighboursParser.swift`
- `Sources/MeshCore/Protocol/PacketBuilder.swift`
- `Sources/MeshCore/Protocol/PacketCodes.swift`
- `Sources/MeshCore/Protocol/PacketParser.swift`
- `Sources/MeshCore/Protocol/PacketSize.swift`
- `Sources/MeshCore/Protocol/Parsers+Auth.swift`
- `Sources/MeshCore/Protocol/Parsers+Messaging.swift`
- `Sources/MeshCore/Protocol/Parsers+Status.swift`
- `Sources/MeshCore/Session/ContactManager.swift`
- `Sources/MeshCore/Session/MeshCoreSession+BinaryProtocol.swift`
- `Sources/MeshCore/Session/MeshCoreSession+Contacts.swift`
- `Sources/MeshCore/Session/MeshCoreSession+DeviceConfig.swift`
- `Sources/MeshCore/Session/MeshCoreSession+Messaging.swift`
- `Sources/MeshCore/Session/MeshCoreSession.swift`
- `Sources/MeshCore/Session/SessionConfiguration.swift`
- `Sources/MeshCore/Transport/WiFiFrameCodec.swift`
- `Sources/MeshCore/Transport/WiFiTransport.swift`
- `Tests/MeshCoreTests/Ed25519ToX25519Tests.swift`
- `Tests/MeshCoreTests/Protocol/LoginSuccessParserTests.swift`
- `Tests/MeshCoreTests/Protocol/RegionTests.swift`
- `Tests/MeshCoreTests/Session/AutoMessageFetchTests.swift`
- `Tests/MeshCoreTests/Session/MeshCoreSessionCommandCorrelationTests.swift`
- `Tests/MeshCoreTests/Transport/WiFiTransportTests.swift`
- `Tests/MeshCoreTests/Validation/DiscoverResponseParsingTests.swift`

## Local additions (6)

- `Sources/MeshCore/Session/MeshCoreSession+CLI.swift`
- `Tests/MeshCoreTests/Protocol/RemoteCLITests.swift`
- `Tests/MeshCoreTests/Protocol/RoomMessageParserTests.swift`
- `Tests/MeshCoreTests/Protocol/TelemetryPushTests.swift`
- `Tests/MeshCoreTests/Validation/MalformedInputRobustnessTests.swift`
- `VENDORED.md`

## Upstream-only files

None.
