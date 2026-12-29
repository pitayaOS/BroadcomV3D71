#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# meshes.sh <soft.dylib> [<random ones, 40 if not said>] [<the first of them, 1>]: draws of meshes (tools/meshes.m, tools/meshes.metal), by this Mac's GPU and by our plug-in on the software GPU
# (tools/soft/build.sh makes it), compared: pictures, and the numbers that object and mesh functions write. With 0 random ones the named cases alone; with "only" as the fourth word the random
# ones alone. MESHES=<case>,<case>: only these.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# -ge 1 ] || { sed -n '6,9p' "$0"; exit 2; }
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
work="${MESHWORK:-$(mktemp -d "${TMPDIR:-/tmp}/meshes.XXXXXX")}"; mkdir -p "$work"
[ -n "${MESHWORK:-}" ] || trap 'rm -rf "$work"' EXIT
xcrun -sdk macosx metal -std=metal3.2 -mmacosx-version-min=26.0 -o "$work/meshes.metallib" tools/meshes.metal
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations -framework Foundation -framework Metal tools/meshes.m "$soft" -o "$work/meshes"
cases=()
if [ -n "${MESHES:-}" ]; then
    IFS=, read -r -a cases <<< "$MESHES"
else
    [ "${4:-}" = only ] || while read -r name; do cases+=("$name"); done < <("$work/meshes" --list)
    for ((i = ${3:-1}; i < ${3:-1} + ${2:-40}; i++)); do cases+=("random$i"); done
fi
V3DREAL=1 perl -e 'alarm 100; exec @ARGV' "$work/meshes" "$work/meshes.metallib" "$work/mac" "${cases[@]}" > "$work/mac.txt" 2>&1 || true
export V3DCACHE="${V3DCACHE:-}" V3DTILEDATA=1 V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" V3DALLOW="${V3DALLOW:-35}"
perl -e 'alarm 400; exec @ARGV' "$work/meshes" "$work/meshes.metallib" "$work/ours" "${cases[@]}" > "$work/ours.txt" 2>&1 || true
failed=0
if [ -z "${MESHES:-}" ] && [ "${4:-}" != only ]; then
    V3DLATE=0 perl -e 'alarm 100; exec @ARGV' "$work/meshes" "$work/meshes.metallib" "$work" --refused > "$work/refused.txt" 2>&1 || failed=1
    grep -E "^(FAILED|refusals)" "$work/refused.txt" || { echo "refusals: FAILED: it ended early"; failed=1; }
fi
python3 - "$work" "${cases[@]}" <<'END' || failed=1
import os, re, sys
work, cases = sys.argv[1], sys.argv[2:]
PICTURE = 160 * 120 * 4
# what the software GPU does not do: nothing of these, since it has lines and four samples
APART = set()
# this Mac's GPU does not show behind a barrier what a fragment function wrote in the same pass: ours has to be as with two passes
OURS = {"same-barrier", "same-barrier-parts", "same-barrier-unnamed", "same-barriers"}
said = {}
for who in "mac", "ours":
    name = None
    for line in open(f"{work}/{who}.txt", errors="replace"):
        if line.startswith("case "):
            name = line[5:].strip()
        elif re.search("FAILED", line):
            said.setdefault((who, name), []).append(line.strip())
def read(who, name):
    try:
        return open(f"{work}/{who}/{name}.raw", "rb").read()
    except OSError:
        return None
wrong = apart = 0
for name in cases:
    a, b = read("mac", name), read("ours", name)
    failed = said.get(("mac", name), []) + said.get(("ours", name), [])
    if a is None or b is None or len(a) != len(b):
        failed.append("one of the two drew nothing")
    else:
        end = len(a) // PICTURE * PICTURE
        near = 1 # of 255: the two GPUs round a colour differently
        far = [i // 4 for i in range(0, end, 4) if any(abs(p - q) > near for p, q in zip(a[i:i + 4], b[i:i + 4]))]
        if far and name not in OURS:
            p = far[0]
            failed.append(f"{len(far)} pixels are not as with this Mac's GPU, the first at {p % 160}, {p // 160 % 120} of picture {p * 4 // PICTURE}: {a[p * 4:p * 4 + 4].hex()} there, {b[p * 4:p * 4 + 4].hex()} here")
        rest = [i for i in range(end, len(a), 4) if a[i:i + 4] != b[i:i + 4]]
        if rest:
            i = rest[0]
            failed.append(f"{len(rest)} numbers are not, the first {(i - end) // 4}: {int.from_bytes(a[i:i + 4], 'little')} there, {int.from_bytes(b[i:i + 4], 'little')} here")
        if name != "reflected" and end >= PICTURE and len(set(a[i:i + 4] for i in range(0, end, 4))) < 2 and name != "writes" and not name.startswith("random"):
            failed.append("nothing is drawn")
    if name.startswith("same-"):
        like = name[5:] if name[5:] in cases else name[5:].rsplit("-", 1)[0]
        for who in ("mac", "ours") if name not in OURS else ("ours",):
            if read(who, like) is not None and read(who, like) != read(who, name):
                failed.append(f"with {'this Mac' if who == 'mac' else 'us'} it is not the picture of {like}")
    for line in failed:
        print(f"{name}: {'(apart) ' if name in APART else 'FAILED: '}{line.removeprefix('FAILED: ')}")
    wrong += bool(failed) and name not in APART
    apart += name in APART
print(f"meshes: {len(cases) - wrong - apart} of {len(cases) - apart} as with this Mac's GPU" + (f"; {apart} apart" if apart else ""))
sys.exit(wrong != 0)
END
exit $failed
