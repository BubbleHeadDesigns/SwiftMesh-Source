#!/bin/bash
# Inspect SwiftMesh without launching it. Run on both builds of each platform.
set -euo pipefail
if [[ $# != 2 || ( $1 != Debug && $1 != Release ) ]]; then
    echo "Usage: $0 Debug|Release /path/to/SwiftMesh.app" >&2
    exit 2
fi
root=$2
exe="$root/SwiftMesh"
if [[ -d "$root/Contents" ]]; then
    root="$root/Contents"
    exe="$root/MacOS/SwiftMesh"
fi
if [[ ! -f "$exe" || ! -x "$exe" ]] ||
   [[ $(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$root/Info.plist") != dev.swiftmesh.mesh ]] ||
   ! /usr/bin/file -b "$exe" | grep -E 'Mach-O .*executable' >/dev/null; then
    echo "Expected a SwiftMesh app with a Mach-O executable" >&2
    exit 2
fi

# Consume the entire strings stream so a reader failure cannot produce a pass.
export LC_ALL=C
/usr/bin/strings -a "$exe" | awk -v mode="$1" '
    /_TtC9SwiftMesh12RouteHistory/ { routing = 1 }
    /SimulatedMesh/ { simulation = 1 }
    /SimulatedMeshView/ { view = 1 }
    /Demo Ridge/ { fixture = 1 }
    /Reset Simulation|Ignore simulated write/ { controls = 1 }
    END {
        if (!routing) {
            print "Missing SwiftMesh RouteHistory control"
            exit 2
        }
        if (mode == "Debug" && !(view && fixture && controls)) {
            print "Debug simulation markers incomplete"
            exit 1
        }
        if (mode == "Release" && (simulation || fixture || controls)) {
            print "Simulation marker in Release"
            exit 1
        }
        print mode " simulation check passed"
    }
'
