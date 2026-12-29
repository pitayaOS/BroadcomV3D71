#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# idle.sh <soft.dylib>: whether a pass leaves out the colours without memory that nothing touches, and no other (tools/idle.m). Each case is drawn by this Mac's GPU, by the plug-in on the V3D in
# software, and there once more with all colours (V3DIDLE=0): the pictures have to be alike, and the start of the binner's list, which has the size of the tiles, another one just where a colour is out.
# With V3DIDLEREADS=0, where a program that reads one colour in the tile counts as reading all, it has to fail.
set -euo pipefail; cd "$(dirname "$0")/.."; soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"
work="$(mktemp -d "${TMPDIR:-/tmp}/idle.XXXXXX")"; trap 'rm -rf "$work"' EXIT; mkdir "$work"/{mac,ours,all,lists,lists-all}
xcrun metal -mmacosx-version-min=26.0 -o "$work/idle.metallib" tools/idle.metal
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal tools/idle.m "$soft" -o "$work/idle"
export V3DKEYED=1 # programs by what decides their way, however small the function
export V3DCACHE="${V3DCACHE:-}" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"
V3DREAL=1 "$work/idle" "$work/idle.metallib" "$work/mac" > "$work/mac.txt" 2>&1
V3DLISTS="$work/lists" perl -e 'alarm 200; exec @ARGV' "$work/idle" "$work/idle.metallib" "$work/ours" > "$work/ours.txt" 2>&1
V3DIDLE=0 V3DLISTS="$work/lists-all" perl -e 'alarm 200; exec @ARGV' "$work/idle" "$work/idle.metallib" "$work/all" > "$work/all.txt" 2>&1
python3 -I - "$work" <<'END'
import glob, os, re, subprocess, sys
work = sys.argv[1]; bad = 0
cases = [l.split(":")[0] for l in open(f"{work}/mac.txt") if ": drawn" in l]
def starts(folder): # of each job that draws: the bytes that say how large the tiles are
    found = []
    for file in sorted(glob.glob(f"{work}/{folder}/job-*.txt")):
        said = subprocess.run([sys.executable, "tools/lists.py", file], capture_output=True, text=True).stdout
        m = re.search(r"TILE_BINNING_MODE_CFG\s+(.*)", said)
        if m: found.append(m[1].strip())
    return found
ours, every = starts("lists"), starts("lists-all")
if not cases or len(ours) != len(cases) or len(every) != len(cases):
    print(f"idle: FAILED: {len(cases)} cases, {len(ours)} and {len(every)} jobs"); print(open(f"{work}/ours.txt").read()[-1500:]); sys.exit(1)
for i, name in enumerate(cases):
    a, b, c = (open(f"{work}/{k}/{name}.raw", "rb").read() for k in ("mac", "ours", "all"))
    far = sum(abs(x - y) > 2 for x, y in zip(a, b)); apart = sum(x != y for x, y in zip(b, c)); out = ours[i] != every[i]
    wrong = far > len(a) * 0.004 or apart != 0 or out != name.startswith("out-"); bad += wrong
    if wrong: print(f"{name}: WRONG: {far} bytes unlike this Mac's, {apart} unlike with all colours, {'a colour' if out else 'nothing'} left out")
print(f"idle: {'ok' if bad == 0 else 'FAILED'}, {len(cases)} passes, {sum(n.startswith('out-') for n in cases)} with a colour left out")
sys.exit(bad != 0)
END
