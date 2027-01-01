#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# inrows.sh <soft.dylib>: kernels that write textures over a program's buffer (tools/inrows.m), with our plug-in and the V3D in software: straight into the rows as it comes, by way of the
# GPU's copy (V3DINROWS=0), and for the 7.1.7: the same bytes, those between the rows too; and as this Mac's GPU writes them, but for the last bit of a channel. "inrows: ok", or what failed.
set -u; cd "$(dirname "$0")/.." || exit 1
soft="${1:-build/soft/soft.dylib}"; case "$soft" in /*) ;; *) soft="$PWD/$soft";; esac
out="$(mktemp -d "${TMPDIR:-/tmp}/inrows.XXXXXX")" || exit 1; mkdir "$out/mac" "$out/110" "$out/010" "$out/17"
trap 'rm -rf "$out"' EXIT
xcrun clang -fobjc-arc -fmodules -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Metal -framework Foundation -o "$out/inrows" tools/inrows.m || exit 1
"$out/inrows" "$out/mac" > "$out/mac.txt" 2> "$out/mac.err" & # (Apple's own, which is a control and nothing more)
one() { V3DINROWS="$1" V3DPATCH="$2" V3DPERF=1 V3DPERFEACH=1 V3DLOG=1 V3DCACHE= V3DBUNDLE="$PWD/build/BroadcomV3D71MTLDriver.bundle" DYLD_INSERT_LIBRARIES="$soft" "$out/inrows" "$out/$1$2" > "$out/$1$2.txt" 2> "$out/$1$2.err"; }
one 1 10 & one 0 10 & one 1 7 & wait
bad=0
copies() { grep -c "v3dperf: a copy" "$out/$1.err"; }
echo "inrows: the CPU copied $(copies 010) times by way of the copy, and $(copies 110) times without"
[ "$(copies 110)" -gt 0 ] && [ $((2 * $(copies 110))) -lt "$(copies 010)" ] || { echo "inrows: FAILED: that is no fewer"; bad=1; }
for way in 110 010 17; do
    grep -q "^on Broadcom" "$out/$way.err" && [ "$(tail -1 "$out/$way.txt")" = end ] || { echo "inrows: FAILED: $way did not get to its end: $(tail -1 "$out/$way.err" | cut -c1-200)"; bad=1; }
    [ "$way" = 010 ] || diff "$out/010.txt" "$out/$way.txt" > "$out/$way.diff" || { echo "inrows: FAILED: other bytes than by the copy, $way: $(grep -c '^>' "$out/$way.diff") lines: $(grep -m 3 '^>' "$out/$way.diff" | tr '\n' ' ')"; bad=1; }
done
python3 -I - "$out" <<'P' || bad=1
import os, sys
out = sys.argv[1]; names = sorted(os.listdir(out + "/mac")); apart, most, wrong = 0, 0, []
for n in names:
    a, b = open(f"{out}/mac/{n}", "rb").read(), open(f"{out}/110/{n}", "rb").read()
    d = [abs(x - y) for x, y in zip(a, b) if x != y]
    apart += bool(d); most = max([most, *d])
    if len(a) != len(b) or (d and int(n.split("-")[0]) in (10, 30, 70, 80) and max(d) > 1) or (d and int(n.split("-")[0]) in (13, 53, 55, 63, 73, 74, 64, 113, 123, 124)):
        wrong.append(n)
print(f"inrows: beside this Mac's GPU: {len(names)} buffers, {apart} apart, by {most} at most; wrong are {' '.join(wrong[:8]) or 'none'}")
sys.exit(bool(wrong) or len(names) != 363)
P
[ $bad = 0 ] && echo "inrows: ok, $(($(wc -l < "$out/110.txt") - 1)) lines" || { echo "inrows: FAILED ($out)"; exit 1; }
