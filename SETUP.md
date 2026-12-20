# Building SwiftMesh 1.0 (31)

Use macOS with Xcode, the iOS SDK, XcodeGen and Python 3. The recovery environment used Xcode 27.3 and XcodeGen 2.48.0. Do not use a live installation or existing data for verification. Swift package resolution may require access to the documentation dependencies or a local cache. This archive does not pin the historical tool versions.

## Unsigned compilation

From a fresh extraction run the following commands. They generate an Xcode project and build the app and widget for a generic iOS device. They do not sign or install anything.

```sh
xcodegen generate
xcodebuild -project SwiftMesh.xcodeproj -scheme 'SwiftMesh iOS' \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath ../DerivedData CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= build
```

## Independent development and tests

Start from another fresh extraction. Choose a new sibling folder and a unique lowercase reverse DNS prefix you control. The helper copies the source tree, rewrites the application and shared group namespace and removes the restricted multicast entitlement by default. The following example is for a simulator.

```sh
python3 scripts/developer-copy.py ../SwiftMeshDev --prefix org.example.labclient
cd ../SwiftMeshDev
xcodegen generate
open SwiftMesh.xcodeproj
```

Select the SwiftMesh iOS scheme and a new iPhone simulator. Use Product → Test. Review test scope and permissions before running. The historical scripts/run-tests.sh also targets macOS. Keep tests away from real accounts, radios and backups.

For a device, configure your own team, unique identifiers, provisioning and permitted capabilities. The helper accepts an optional ten-character team ID via --team. Only use --multicast with permission for that capability. Review all targets, including widget entitlements and application groups. Never reuse the official app identity. A successful unsigned build alone does not verify signing, installation or device behavior.
