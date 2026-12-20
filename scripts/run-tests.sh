#!/usr/bin/env bash
#
# Runs every test suite locally on a Mac. This is the project's stand-in
# for hosted CI (none is configured, to avoid runner charges).
#
#   scripts/run-tests.sh            MeshCore package tests + macOS app tests
#   scripts/run-tests.sh --ios      also run the app tests on an iOS simulator
#   scripts/run-tests.sh --package  MeshCore package tests only
#
# Needs Xcode 16+ and XcodeGen (brew install xcodegen). Exits non-zero on
# the first failing suite.

set -euo pipefail

cd "$(dirname "$0")/.."

run_ios=false
package_only=false
for arg in "$@"; do
  case "$arg" in
    --ios) run_ios=true ;;
    --package) package_only=true ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

step() { printf '\n==> %s\n' "$1"; }

step "MeshCore package tests"
(cd Packages/MeshCore && swift test)

if $package_only; then
  step "Done (package only)"
  exit 0
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "XcodeGen not found. Install it with: brew install xcodegen" >&2
  exit 1
fi

step "Generating the Xcode project"
xcodegen generate --quiet

# Derived data goes to a throwaway folder under /tmp so a test run never
# writes into the repo (build/ products were once committed by accident).
derived="$(mktemp -d -t swiftmesh-tests)"
trap 'rm -rf "$derived"' EXIT

step "App tests (macOS)"
xcodebuild test \
  -project SwiftMesh.xcodeproj \
  -scheme "SwiftMesh macOS" \
  -destination "platform=macOS" \
  -derivedDataPath "$derived" \
  CODE_SIGNING_ALLOWED=NO \
  -quiet

if $run_ios; then
  simulator="$(xcrun simctl list devices available | sed -n 's/^ *\(iPhone[^(]*\) (.*/\1/p' | head -1 | sed 's/ *$//')"
  if [ -z "$simulator" ]; then
    echo "No available iPhone simulator found." >&2
    exit 1
  fi
  step "App tests (iOS, $simulator)"
  xcodebuild test \
    -project SwiftMesh.xcodeproj \
    -scheme "SwiftMesh iOS" \
    -destination "platform=iOS Simulator,name=$simulator" \
    -derivedDataPath "$derived" \
    CODE_SIGNING_ALLOWED=NO \
    -quiet
fi

step "All tests passed"
