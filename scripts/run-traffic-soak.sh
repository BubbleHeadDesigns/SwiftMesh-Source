#!/usr/bin/env bash
# Run a synthetic day of mesh-wide traffic against the committed app sources.
# Requires macOS, Xcode and XcodeGen. No radio or MQTT connection is opened.
set -euo pipefail
cd "$(dirname "$0")/.."
revision=$(git rev-parse --verify "${1:-HEAD}^{tree}")
echo "Traffic soak using app sources at $revision"
lab=$(mktemp -d "${TMPDIR:-/tmp}/SwiftMeshSoak.XXXXXXXX")
trap 'rm -rf "$lab"' EXIT
git archive "$revision" SwiftMesh Packages/MeshCore Packages/Codec2 scripts/TrafficSoak.swift | tar -xf - -C "$lab"
cp "$lab/scripts/TrafficSoak.swift" "$lab/SwiftMesh/"
cd "$lab"
sed -i '' '/^@main$/d' SwiftMesh/App/SwiftMeshApp.swift
cat >project.yml <<'YAML'
name: TrafficSoak
packages:
  CVoice:
    path: Packages/Codec2
  MeshCore:
    path: Packages/MeshCore
targets:
  TrafficSoak:
    type: application
    platform: macOS
    deploymentTarget: "15.0"
    sources:
      - path: SwiftMesh
        excludes: ["Info.plist", "**/*.entitlements", "Resources/**", "LaunchScreen.storyboard", "**/*.xcassets"]
    dependencies:
      - package: CVoice
      - package: MeshCore
      - sdk: libsqlite3.tbd
    settings:
      base:
        GENERATE_INFOPLIST_FILE: YES
        PRODUCT_BUNDLE_IDENTIFIER: dev.swiftmesh.validation.trafficsoak
        SWIFT_VERSION: "6.0"
        ENABLE_DEBUG_DYLIB: NO
        PRODUCT_MODULE_NAME: SwiftMesh
YAML
xcodegen generate
if ! xcodebuild -scheme TrafficSoak -configuration Debug -destination 'platform=macOS' \
    -derivedDataPath "$lab/dd" -skipPackageUpdates -jobs 4 CODE_SIGNING_ALLOWED=NO \
    'OTHER_SWIFT_FLAGS=$(inherited) -j3' build >build.log 2>&1; then
    cat build.log >&2
    exit 1
fi
/usr/bin/time -l "$lab/dd/Build/Products/Debug/TrafficSoak.app/Contents/MacOS/TrafficSoak"
