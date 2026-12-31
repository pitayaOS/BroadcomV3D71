#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# hiddencost.sh <soft.dylib> [<commit before it, d6cae1b> [<rounds, 60>]]: what looking for hidden draws takes the processor, in instructions (tools/hiddencost.m): this source against that of the commit, built with the
# same flags, and with V3DHIDDEN=0. Nothing is drawn. SCENES=<file of tools/recorded.py>: these pictures too (tools/recorded.m, TIMES=2). KEEP=<folder>
set -euo pipefail; cd "$(dirname "$0")/.."; soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; before="${2:-d6cae1b}"; rounds="${3:-60}"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/hiddencost.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work/programs"
built() { # <name> <folder of the source>
    [ -d "$work/$1.bundle" ] && return
    cp -R build/BroadcomV3D71MTLDriver.bundle "$work/$1.bundle"
    xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O2 -flto -mno-outline -fobjc-arc -fmodules -w -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface \
        -IBroadcomV3D71 -I"$2/mesa" -Icompiler -o "$work/$1.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$2"/*.m "$2"/*.c
    codesign -f -s - "$work/$1.bundle" 2> /dev/null
}
mkdir -p "$work/source"; git archive "$before" BroadcomV3D71MTLDriver | tar -x -C "$work/source"
built before "$work/source/BroadcomV3D71MTLDriver" & built now BroadcomV3D71MTLDriver & wait
xcrun metal -mmacosx-version-min=26.0 -o "$work/hidden.metallib" tools/hidden.metal; xcrun metal -mmacosx-version-min=26.0 -o "$work/recorded.metallib" tools/recorded.metal
for t in hiddencost recorded; do
    xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O2 -g -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal -framework IOSurface "tools/$t.m" "$soft" -o "$work/$t" 2>&1 | { grep -v "built for newer" || true; }
done
export V3DCACHE="$work/programs" V3DSOFTBREAK=5 V3DPATCH=10
way() { # <name> <bundle> <V3DHIDDEN>
    V3DHIDDEN=$3 V3DBUNDLE="$work/$2.bundle" "$work/hiddencost" "$work/hidden.metallib" "$rounds" > "$work/$1.txt" 2> "$work/$1.log" || { echo "$1: FAILED: $(tail -1 "$work/$1.txt")"; exit 1; }
    [ -z "${SCENES:-}" ] || V3DHIDDEN=$3 V3DBUNDLE="$work/$2.bundle" TIMES=2 "$work/recorded" "$work/recorded.metallib" "$SCENES" 20 > "$work/$1-pictures.txt" 2>> "$work/$1.log"
}
way warm now 1; way before before 1; way off now 0; way on now 1; way before-again before 1
python3 -I - "$work" <<'P'
import re, sys
read = lambda n: {m[1]: (float(m[2]), float(m[3]), m[4]) for l in open(f"{sys.argv[1]}/{n}.txt") if (m := re.match(r"(\S+) encoding ([\d.]+) running ([\d.]+) thousand; (.*)", l))}
ways = {n: read(n) for n in ("before", "before-again", "off", "on")}
print("thousands of instructions to encode and to run: before (and once more) | with it, V3DHIDDEN=0 | with it")
for s in ways["before"]:
    b, c, o, w = (ways[n][s] for n in ways)
    print(f"{s:8} {b[0]:9.1f} {b[1]:9.1f} ({c[0]:.1f} {c[1]:.1f}) | {o[0] - b[0]:+8.1f} {o[1] - b[1]:+8.1f} | {w[0] - b[0]:+8.1f} {w[1] - b[1]:+8.1f}, {100 * (w[0] + w[1] - b[0] - b[1]) / (b[0] + b[1]):+.1f} % in all; {w[2]}")
try: files = {n: open(f"{sys.argv[1]}/{n}-pictures.txt").read() for n in ways}
except FileNotFoundError: sys.exit()
got = {n: {} for n in ways}
for n, text in files.items():
    for m in re.finditer(r"(\S+)\.\d+ encoding ([\d.]+), running ([\d.]+) million", text): got[n].setdefault(m[1], []).append((1e3 * float(m[2]), 1e3 * float(m[3])))
for s in got["before"]:
    least = {n: [sorted(v[k] for v in got[n][s])[len(got[n][s]) // 4] for k in (0, 1)] for n in ways}
    b, c, o, w = (least[n] for n in ways)
    print(f"{s:8} {b[0]:9.1f} {b[1]:9.1f} ({c[0]:.1f} {c[1]:.1f}) | {o[0] - b[0]:+8.1f} {o[1] - b[1]:+8.1f} | {w[0] - b[0]:+8.1f} {w[1] - b[1]:+8.1f}, {100 * (w[0] + w[1] - b[0] - b[1]) / (b[0] + b[1]):+.1f} % in all")
P
