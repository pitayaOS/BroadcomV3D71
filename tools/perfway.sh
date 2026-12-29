#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# perfway.sh <soft.dylib>: whether V3DPERF=2 (v3dperf=2) brings each line of v3dperf to the kext too, whole, in pieces that it takes; and V3DPERF=1 none. No GPU of this Mac.
set -euo pipefail; cd "$(dirname "$0")/.."; soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"
work="$(mktemp -d "${TMPDIR:-/tmp}/perfway.XXXXXX")"; trap 'rm -rf "$work"' EXIT
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -Wno-unused-parameter -Wno-deprecated-declarations -framework Foundation -framework Metal tools/frame.m "$soft" -o "$work/frame" 2> /dev/null
export V3DKEYED=1 V3DCOVERED=2 V3DPERFEACH=1 V3DLOG=1 V3DSOFTLOG=1 V3DCACHE="${V3DCACHE:-}" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"
for way in 1 2; do V3DPERF=$way perl -e 'alarm 200; exec @ARGV' "$work/frame" "$work/pictures" 60 > /dev/null 2> "$work/$way.txt"; done
python3 -I - "$work" <<'END'
import sys
bad = 0
for way in "12":
    system, kernel, long = [], [], 0
    for row in open(f"{sys.argv[1]}/{way}.txt", errors="replace").read().split("\n"):
        if row.startswith(("BroadcomV3D71Device: v3dperf: ", "BroadcomV3D71Device: v3dpicture ")): system.append(row[len("BroadcomV3D71Device: "):])
        elif row.startswith("kernel: TOO LONG"): long += 1
        elif row.startswith(("kernel: v3dperf: ", "kernel: v3dpicture ")): kernel.append(row[len("kernel: "):].rstrip("\0"))
        elif row.startswith("kernel: v3dperf+ "): kernel[-1] += row[len("kernel: v3dperf+ "):].rstrip("\0")
    most = max(map(len, system), default=0); right = kernel == (system if way == "2" else []) and long == 0 and len(system) > 20 and most > 300; bad += not right
    print(f"perfway {way}: {'ok' if right else 'FAILED'}: {len(system)} lines, the longest of {most} letters; {len(kernel)} in the kernel's log, {long} too long for the kext")
sys.exit(bad != 0)
END
