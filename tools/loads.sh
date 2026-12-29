#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# loads.sh <soft.dylib> [<random scenes, 40 if not said>]: whether a pass leaves out the loads that it may, and no other. tools/loads.m's cases are drawn three times: by this Mac's GPU, by our
# plug-in on the software GPU (tools/soft/build.sh makes it), and there once more with every load (V3DLOADS=1). In a tile that is not loaded that GPU has what the tile before it left, as
# the V3D has, so a load too few is a wrong picture. V3DCOVERED=2: these pictures are small, and else nothing in them is worth being looked at. The job files say which groups of tiles are loaded (tools/loads.py --check).
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# -ge 1 ] || { sed -n '6,9p' "$0"; exit 2; }
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
work="$(mktemp -d "${TMPDIR:-/tmp}/loads.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations -framework Foundation -framework Metal tools/loads.m "$soft" -o "$work/loads"
"$work/loads" --list > "$work/want.txt"
cases=()
while read -r name _; do cases+=("$name"); done < "$work/want.txt"
for ((i = 1; i <= ${2:-40}; i++)); do cases+=("random$i"); done
mkdir "$work/lists"
V3DREAL=1 perl -e 'alarm 100; exec @ARGV' "$work/loads" "$work/mac" "${cases[@]}" > /dev/null
export V3DCACHE="${V3DCACHE:-}" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"
V3DCOVERED=2 V3DLISTS="$work/lists" perl -e 'alarm 400; exec @ARGV' "$work/loads" "$work/ours" "${cases[@]}" > "$work/said.txt" 2>&1 || true
V3DLOADS=1 perl -e 'alarm 400; exec @ARGV' "$work/loads" "$work/loaded" "${cases[@]}" > /dev/null 2>&1 || true
mv "$work/said.txt" "$work/lists/said.txt"
failed=0
python3 tools/loads.py --check "$work/lists" "$work/want.txt" || failed=1
told="$(grep -c "^case " "$work/lists/said.txt" || true)"; [ "$told" = "${#cases[@]}" ] || { echo "loads: FAILED: $told of ${#cases[@]} cases were drawn"; failed=1; }
python3 - "$work" <<'END' || failed=1
import os, sys
work = sys.argv[1]
# what cannot be compared with this Mac's GPU: it does not say what a pass that samples its own target has; the lines of triangles, which each of the two GPUs may lead through a pixel beside the other's; refused; four samples are in no picture; and the software GPU
# moves a depth of 0 so far that it draws nothing, where this Mac's GPU draws it (what a V3D does is not known, and why such a draw covers nothing)
APART = {"biased", "cut", "data-cut", "turned-cut", "cut-twice", "turned-cut-twice", "cut-moved", "cut-found", "cut-painted", "lines", "writes-vertices", "samples", "samples-between", "samples-coverage"}
wrong = 0
for other, what in ("mac", "this Mac's GPU"), ("loaded", "every load"):
    same = count = 0
    for file in sorted(os.listdir(f"{work}/{other}")):
        name = file[:-4]
        if other == "mac" and (name in APART or name.startswith("random")):  # (random edges between pixels are rounded otherwise by the two)
            continue
        a = open(f"{work}/{other}/{file}", "rb").read()
        try:
            b = open(f"{work}/ours/{file}", "rb").read()
        except OSError:
            b = b""
        near = 2 if other == "mac" else 0
        far = [i // 4 for i in range(0, len(a), 4) if any(abs(p - q) > near for p, q in zip(a[i:i + 4], b[i:i + 4]))] if len(a) == len(b) else [0]
        count += 1
        same += not far
        if far:
            print(f"{name}: FAILED: {len(far)} pixels are not as with {what}, the first at {far[0] % 330}, {far[0] // 330 % 200}")
    print(f"pictures: {same} of {count} as with {what}")
    wrong += same != count or count == 0
for file in sorted(os.listdir(f"{work}/ours")):
    if file.startswith("turned-") and open(f"{work}/ours/{file}", "rb").read() != open(f"{work}/ours/{file[7:]}", "rb").read():
        print(f"{file[:-4]}: FAILED: it is not the picture of {file[7:-4]}")
        wrong += 1
    if file.startswith("parted-") and open(f"{work}/ours/{file}", "rb").read() != open(f"{work}/ours/cut-{file[7:]}", "rb").read():
        print(f"cut-{file[7:-4]}: FAILED: it is not the picture of {file[:-4]}, which has two passes")
        wrong += 1
sys.exit(wrong != 0)
END
exit $failed
