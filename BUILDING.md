# Building SwiftMesh 1.0.2 (40)

Made by BubbleHead Designs

Use a clean copy. The reference project records the original bundle and group identifiers with blank signing teams. Do not sign or run that identity as a development fork. XcodeGen creates the project from project.yml and may rewrite generated metadata.

## Tools and dependencies

Local validation used Apple Silicon, macOS 27.3, Xcode 27.3 (27C47), XcodeGen 2.48.0, Python 3 and an iOS 27.2 Simulator. The original release used Xcode 27.2. Deployment targets are iOS 18, watchOS 11 and macOS 15. The MeshCore manifest requires Swift tools 6.2 or later. These are distinct from the tested host versions.

The local packages are Packages/Codec2 and Packages/MeshCore. Ordinary builds use the generated tables already in the tree. To regenerate and compare them, follow [the Codec2 guide](Packages/Codec2/MODIFICATIONS.md). The MeshCore manifest declares the DocC plugin. Package resolution may require network access. The following revisions were observed during validation. The manifest allows compatible updates, so check the generated Package.resolved files before comparing builds.

| Package | Version | Revision |
| --- | --- | --- |
| swift-docc-plugin | 1.5.0 | 647c708be89f834fa6a6d4945442793a77ddf5b6 |
| swift-docc-symbolkit | 1.0.0 | b45d1f2ed151d057b54504d653e0da5552844e34 |

## Independent developer copy

From the source root, choose a unique lowercase reverse DNS prefix you control. The following example uses a reserved demonstration namespace. The destination must be new and outside the input tree.

```sh
python3 scripts/developer-copy.py ../SwiftMesh-Dev --prefix org.example.myclient
cd ../SwiftMesh-Dev
xcodegen generate
open SwiftMesh.xcodeproj
```

The tool copies a clean source distribution and substitutes the prefix in project settings, entitlements, shared containers, service names, widget identifiers, type identifiers and related checks. The main app becomes org.example.myclient.mesh and the group becomes group.org.example.myclient.mesh. The Watch companion and both extensions follow the new host identifier. Notification, Keychain and BLE state use the new namespace. Protocol strings such as the meshcore URL scheme remain shared. Use disposable environments for testing. A different bundle ID alone does not isolate every filesystem path or URL handler. Do not use the helper to sanitize a working directory or publish the generated copy.

For your own provisioned builds, pass --team followed by your team ID with the original copy command. Use a new destination each time. Register matching App IDs and App Groups under your own team. Verify capabilities for each target, including Time Sensitive Notifications. The app-specific multicast entitlement is omitted by default. Only use --multicast if Apple has authorized it for your identifier. Multicast behavior is not guaranteed without that entitlement. No signing material or account access is supplied. Device signing and entitlement approval were outside the validation.

## Compile without signing

Run in the generated developer copy. To compare this revision using its reference identifiers, generate a disposable copy of the supplied project instead, override the team as below and only compile it. Use fresh output directories.

```sh
xcodebuild -project SwiftMesh.xcodeproj -scheme 'SwiftMesh iOS' \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath ../Derived-iOS CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= build

xcodebuild -project SwiftMesh.xcodeproj -scheme 'SwiftMesh macOS' \
  -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath ../Derived-Mac CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= \
  'ARCHS=arm64 x86_64' ONLY_ACTIVE_ARCH=NO build
```

The iOS Release scheme embeds the iOS widget, Watch application and complication. These are unsigned build products, not installation packages.

## Regression tests

```sh
(cd Packages/MeshCore && swift test)
python3 scripts/check-privacy-manifests.py
python3 scripts/check-localizations.py
```

For hosted tests use a disposable Mac user and a fresh Simulator. In the generated developer project's Debug scheme, set the test host launch argument -SimulatedMesh and ensure the Test action inherits launch arguments. Select SwiftMesh macOS or SwiftMesh iOS, then run Product → Test. The simulation argument bypasses ordinary Bluetooth initialization and the persistent app launch path. Use synthetic fixtures. Leave LIVE_MESHCORE_MAP and LIVE_MESH_FEED unset to skip the two optional live services. The original scripts/run-tests.sh chooses a simulator automatically and does not configure this isolation.

The validation run used build-for-testing and test-without-building with an edited copy of each generated test run file, all test identifiers retained, parallel testing disabled and a separate home for the Mac host. Source-level assertions were unchanged.

## Replacing Codec2

Edit the library in the disposable developer copy, preserving license notices and recording your changes. If you changed the generation inputs, generate into a new folder, review and replace the relevant vendor outputs. Rebuild the app schemes. The local CVoice package compiles the replacement and links it into the executables without the original developer's signing keys. Use your own valid signing setup to install on hardware.
