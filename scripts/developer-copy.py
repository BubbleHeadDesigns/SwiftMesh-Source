#!/usr/bin/env python3
# Modified 2026-12-20 by BubbleHead Designs for source distribution (support empty signing settings).
"""Prepare an independent XcodeGen source tree. Never writes into the input tree."""
import argparse
from pathlib import Path
import re
import shutil

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("output", type=Path, help="new directory outside this source tree")
parser.add_argument("--prefix", required=True, help="your reverse DNS namespace, e.g. org.example.myclient")
parser.add_argument("--team", default="", help="optional ten-character Apple team ID")
parser.add_argument("--multicast", action="store_true", help="keep only if authorized for your own app ID")
args = parser.parse_args()
src = Path(__file__).resolve().parents[1]
dest = args.output.resolve()
if dest == src or src in dest.parents or dest.exists():
    parser.error("choose a new destination outside the source tree")
if not re.fullmatch(r"[a-z][a-z0-9]*(?:\.[a-z][a-z0-9]*)+", args.prefix) or args.prefix == "dev.swiftmesh":
    parser.error("use a different lowercase reverse DNS prefix with alphanumeric labels")
if args.team and not re.fullmatch(r"[A-Z0-9]{10}", args.team):
    parser.error("invalid team ID")
spec = (src / "project.yml").read_text()
if spec.count('DEVELOPMENT_TEAM: ""') != 5 or "bundleIdPrefix: dev.swiftmesh" not in spec:
    parser.error("expected the revision 3 build 40 project specification")
root_files = (
    "LICENSE", "project.yml", ".gitignore", "ARCHITECTURE.md", "BUILDING.md",
    "CHANGELOG.md", "CONTRIBUTING.md", "PRIVACY.md", "README.md",
    "RELEASE_PROVENANCE.md", "SECURITY.md", "TESTING.md",
    "THIRD_PARTY_NOTICES.md", "TRADEMARKS.md", "SOURCES.md",
)
for name in root_files:
    if not (src / name).is_file():
        parser.error(f"missing distribution file {name}")
dest.mkdir()
ignore = shutil.ignore_patterns(".git", ".build", ".swiftpm", "build", "*.xcodeproj", "*.xcworkspace",
                               "__pycache__", ".DS_Store", "*.p8", "*.p12", "*.mobileprovision")
for folder in ("SwiftMesh", "SwiftMeshWatch", "SwiftMeshWidgets", "SwiftMeshWatchWidgets",
               "SwiftMeshTests", "Packages", "scripts"):
    shutil.copytree(src / folder, dest / folder, ignore=ignore)
for name in root_files:
    shutil.copy2(src / name, dest / name)
for f in dest.rglob("*"):
    rel = f.relative_to(dest)
    if not f.is_file() or rel.parts[0] == "Packages" or f.name == "developer-copy.py":
        continue
    if f.suffix not in (".swift", ".yml", ".plist", ".entitlements", ".py", ".sh"):
        continue
    original = f.read_text()
    text = original.replace("dev.swiftmesh", args.prefix)
    if rel.as_posix() == "project.yml":
        text = re.sub('DEVELOPMENT_TEAM: ""', 'DEVELOPMENT_TEAM: "' + args.team + '"', text)
    if f.name == "SwiftMesh-iOS.entitlements":
        start = text.index("<!-- TAK Gateway")
        end = text.index("-->", start) + 3
        text = text[:start] + text[end:]
        if not args.multicast:
            text = text.replace("<key>com.apple.developer.networking.multicast</key>\n\t<true/>", "")
            if "com.apple.developer.networking.multicast" in text:
                raise ValueError("unexpected multicast declaration")
    if text != original:
        f.write_text(text)
        print(rel)
print("Generated source copy for", args.prefix + ".mesh", "in", dest)
