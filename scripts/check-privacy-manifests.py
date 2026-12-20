#!/usr/bin/env python3
"""Verify SwiftMesh's reviewed privacy declarations in source or a release archive."""
import argparse
import plistlib
from pathlib import Path

BASE = "dev.swiftmesh.mesh"
HOST = "SwiftMesh"
TARGETS = {BASE: HOST, BASE + ".widgets": "SwiftMeshWidgets",
           BASE + ".watchkitapp": "SwiftMeshWatch",
           BASE + ".watchkitapp.widgets": "SwiftMeshWatchWidgets"}
DEFAULTS = "NSPrivacyAccessedAPICategoryUserDefaults"
TIMESTAMP = "NSPrivacyAccessedAPICategoryFileTimestamp"
REASONS = {
    HOST: {DEFAULTS: {"CA92.1", "1C8F.1"}, TIMESTAMP: {"C617.1"}},
    "SwiftMeshWidgets": {DEFAULTS: {"CA92.1", "1C8F.1"}},
    "SwiftMeshWatch": {DEFAULTS: {"CA92.1"}},
    "SwiftMeshWatchWidgets": {},
}


def check(target, path):
    data = plistlib.loads(path.read_bytes())
    if data.get("NSPrivacyTracking") is not False or data.get("NSPrivacyTrackingDomains"):
        raise SystemExit(f"{path} requires tracking review")
    rows = data["NSPrivacyAccessedAPITypes"]
    actual = {row["NSPrivacyAccessedAPIType"]: set(row["NSPrivacyAccessedAPITypeReasons"])
              for row in rows}
    if len(actual) != len(rows) or actual != REASONS[target]:
        raise SystemExit(f"{path} unexpected required reasons {actual}")
    expected = []
    if target == HOST:
        expected.append(dict(NSPrivacyCollectedDataType="NSPrivacyCollectedDataTypePreciseLocation",
                             NSPrivacyCollectedDataTypeLinked=False,
                             NSPrivacyCollectedDataTypeTracking=False,
                             NSPrivacyCollectedDataTypePurposes=["NSPrivacyCollectedDataTypePurposeAppFunctionality"]))
    if data["NSPrivacyCollectedDataTypes"] != expected:
        raise SystemExit(f"{path} requires collection review")
    for row in data["NSPrivacyCollectedDataTypes"]:
        for key in ("NSPrivacyCollectedDataTypeLinked", "NSPrivacyCollectedDataTypeTracking"):
            if row[key] is not False:
                raise SystemExit(f"{path} invalid {key}")
    print(target, "privacy checks passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", nargs="?", type=Path)
    archive = parser.parse_args().archive
    if archive is None:
        for target in TARGETS.values():
            check(target, Path(__file__).resolve().parents[1] / target / "PrivacyInfo.xcprivacy")
        return
    app = archive / "Products/Applications/SwiftMesh.app"
    mac = (app / "Contents").is_dir()
    pending = {BASE} if mac else set(TARGETS)
    for bundle in [app, *app.rglob("*.app"), *app.rglob("*.appex")]:
        root = bundle / "Contents" if mac else bundle
        identifier = plistlib.loads((root / "Info.plist").read_bytes())["CFBundleIdentifier"]
        if identifier not in pending:
            raise SystemExit(f"Unexpected bundle {identifier}")
        pending.remove(identifier)
        check(TARGETS[identifier], (root / "Resources" if mac else root) / "PrivacyInfo.xcprivacy")
    if pending:
        raise SystemExit(f"Missing bundles {pending}")


if __name__ == "__main__":
    main()
