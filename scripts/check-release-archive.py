#!/usr/bin/env python3
"""Check a local SwiftMesh archive without launching, exporting or uploading it."""
import argparse
from pathlib import Path
import plistlib
import subprocess


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def uuids(path):
    output = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", path], text=True)
    return {line.split()[1] for line in output.splitlines() if line.startswith("UUID: ")}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("platform", choices=["iOS", "macOS"])
    parser.add_argument("version")
    parser.add_argument("build")
    args = parser.parse_args()
    app = args.archive / "Products/Applications/SwiftMesh.app"
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    subprocess.run(["bash", Path(__file__).with_name("check-simulation-isolation.sh"),
                    "Release", app], check=True)
    for pattern in ("*.xctest", "*.debug.dylib", "__preview.dylib"):
        require(not any(app.rglob(pattern)), f"Unexpected test or debug artifact {pattern}")
    base = "dev.swiftmesh.mesh"
    mac = args.platform == "macOS"
    expected = {base}
    if not mac:
        expected.update(base + suffix for suffix in
                        [".widgets", ".watchkitapp", ".watchkitapp.widgets"])
    bundles = [app, *app.rglob("*.app"), *app.rglob("*.appex")]
    for bundle in bundles:
        root = bundle / "Contents" if mac else bundle
        info = plistlib.loads((root / "Info.plist").read_bytes())
        identifier = info["CFBundleIdentifier"]
        require(identifier in expected, f"Unexpected or duplicate bundle {identifier}")
        expected.remove(identifier)
        platform = "macosx" if mac else ("watchos" if ".watchkitapp" in identifier else "iphoneos")
        require(info["DTPlatformName"] == platform, f"Wrong platform for {identifier}")
        if identifier == base:
            resources = root / "Resources" if mac else root
            require(any((resources / "Metadata.appintents").glob("*")), "Missing App Intents metadata")
            for permission in ("BluetoothAlways", "LocationWhenInUse", "Microphone", "LocalNetwork"):
                require(info.get(f"NS{permission}UsageDescription"), f"Missing {permission} purpose")
            if not mac:
                require(info.get("NSCameraUsageDescription"), "Missing camera purpose")
        require(info["CFBundleVersion"] == args.build and
                info["CFBundleShortVersionString"] == args.version, f"Version mismatch in {identifier}")
        manifest = (root / "Resources" if mac else root) / "PrivacyInfo.xcprivacy"
        privacy = plistlib.loads(manifest.read_bytes())
        require(privacy.get("NSPrivacyTracking") is False, f"Review tracking in {identifier}")
        entitlements = plistlib.loads(subprocess.check_output(
            ["codesign", "-d", "--entitlements", "-", "--xml", bundle], stderr=subprocess.DEVNULL))
        if entitlements.get("get-task-allow") or entitlements.get("com.apple.security.get-task-allow"):
            print(f"{identifier} permits debugging. Verify distribution signing before upload.")
        if mac:
            require(entitlements.get("com.apple.security.app-sandbox"), "Missing Mac sandbox")
        else:
            require(entitlements.get("application-identifier", "").endswith("." + identifier),
                    f"Signed app ID mismatch in {identifier}")
            require("group." + base in entitlements.get("com.apple.security.application-groups", []),
                    f"Missing shared group in {identifier}")
        executable = (root / "MacOS" if mac else root) / info["CFBundleExecutable"]
        symbols = args.archive / "dSYMs" / (bundle.name + ".dSYM")
        ids = uuids(executable)
        require(ids and ids == uuids(symbols), f"Symbol mismatch in {identifier}")
        print(identifier, args.version, args.build, info["DTPlatformName"],
              len(ids), "matching UUID(s)", sorted(entitlements))
    require(not expected, f"Missing bundles {expected}")
    print("Local archive checks passed")


if __name__ == "__main__":
    main()
