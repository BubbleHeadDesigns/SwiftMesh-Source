# Testing SwiftMesh

Use synthetic conversations, invented contact names and a fresh development identity. Follow [Building SwiftMesh](BUILDING.md) to generate a developer copy. The helper copies the build inputs and all eleven top-level guides. The provenance and test results refer to the original snapshot.

## Try the simulation

This is a focused route demonstration in a Debug build. It does not need a companion, a GPS fix or an existing conversation.

1. In Xcode, choose **SwiftMesh iOS** with a fresh Simulator or **SwiftMesh macOS** in a disposable user account. Open **Edit Scheme → Run → Arguments**.
2. Enable `-SimulatedMesh` under launch arguments, use Debug and run. Check for the simulation banner and **Demo Ridge · paths**. If the regular device screen appears, stop and check the argument before continuing.
3. Switch **Operator** between **North**, **South** and **No GPS**. Choose **Find Best Route**. Check the selection and compare it with **Active**.
4. Choose an eligible path different from the active one. Turn on **Ignore simulated write** and select **Restore Selected Path**. Expect a verification failure. An already-active route will skip the write, so it cannot exercise this failure.
5. Turn off **Ignore simulated write**. Restore again and check the active path. Choose **Simulate Reply** and **Simulate Timeout**. Check the counters on the active path, even if you highlight another path.
6. Choose **Reset Simulation**. Remove the launch argument before normal operation.

The [fixture](SwiftMesh/Services/SimulatedMesh.swift) and [controls](SwiftMesh/Views/Diagnostics/SimulatedMeshView.swift) are Debug-only. The [launch branch](SwiftMesh/App/SwiftMeshApp.swift) bypasses normal radio startup. This exercise cannot verify real reception, background scheduling or persistence across a device restart.

## Automated checks

In the developer copy, run the checks that apply to your change.

```sh
(cd Packages/MeshCore && swift test)
python3 scripts/check-privacy-manifests.py
python3 scripts/check-localizations.py
bash Packages/Codec2/regenerate.sh
```

For application tests, use **Product → Test** on each applicable app scheme. Make sure the Test action inherits `-SimulatedMesh`. Use separate build directories for Release and Debug comparisons. Check the test report for skipped cases, especially if you expected a live service to run.

| Setting | Effect |
| --- | --- |
| Leave `LIVE_MESHCORE_MAP` unset | Skip the external map-directory check. |
| Leave `LIVE_MESH_FEED` unset | Skip the live Comchan feed check. |

The two [map](SwiftMeshTests/MeshCoreMapDirectoryTests.swift) and [feed](SwiftMeshTests/MeshWideTrafficTests.swift) checks opt in by variable presence. Setting a value of zero still defines the variable. Keep both unset for local regression work.

## Hardware checks when available

Use a separate test profile and authorized equipment. Avoid operational channels, actual emergency alerts and shared gateways. Record the platform, OS, radio model, firmware and whether a debugger was attached. Redact unique identifiers.

| Scenario | Expected evidence |
| --- | --- |
| One companion, brief range loss | Observe the connection state before loss and after return. Record any manual intervention and whether queued messages are retrieved. Repeat with the screen locked, without promising a fixed reconnect interval. |
| Channel with unread messages | Open at the unread marker, use the down arrow, then return immediately. Check that the row clears when all incoming messages have been read. Repeat by scrolling. Confirm another channel's badge is unchanged. |
| Known responding peer | Record the active path first. Check a reply against the same path. A timeout without an earlier success is not evidence of a new successful route. |
| Synthetic backup on a disposable installation | Export, try a wrong password and confirm existing data remains. Restore with the correct password and confirm replacement only on that disposable installation. Check contacts and messages after reopening. |

Mark unavailable scenarios as untested. Do not count a simulated response as an over-the-air acknowledgment. See [release evidence](RELEASE_PROVENANCE.md) for what was actually exercised on this snapshot.
