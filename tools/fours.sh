#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# fours.sh <soft.dylib> [<case>...]: passes of four samples a pixel (tools/fours.m) with our plug-in on the V3D in software, as a 7.1.10 and as a 7.1.7: every sample's colour, depth and stencil,
# and the means, against what the processor works out. Then once more with V3DWIDEFOUR=1, and with it the passes of more than 4096 pixels a side. Nothing is asked of this Mac's GPU.
# What it does not show is whether a V3D takes a pass of four samples beyond 4096 at all: that say the scenes four-wide and four-high of tools/visit/plan.txt on a Pi.
#
set -euo pipefail; cd "$(dirname "$0")/.."; [ $# -ge 1 ] || { sed -n '6,8p' "$0"; exit 2; }
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; shift; work=build/fours; mkdir -p "$work"; failed=0
xcrun clang -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal tools/fours.m "$soft" -o "$work/fours"
export V3DCACHE="${V3DCACHE:-}" V3DLOG=1 V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" V3DSTALE="${V3DSTALE:-5a}"
for run in "10 0" "7 0" "10 1"; do
    read -r chip wide <<< "$run"; name="$chip-$wide"
    V3DPATCH=$chip V3DWIDEFOUR=$wide "$work/fours" - "$@" > "$work/$name.txt" 2> "$work/$name.log" || true
    [ $# != 0 ] && want="[1-9][0-9]*" || { [ "$wide" = 0 ] && want=18 || want=23; }
    grep -q "^on .*V3D" "$work/$name.txt" && grep -q "^fours: $want cases, 0 wrong" "$work/$name.txt" \
        || { echo "fours: FAILED: patch $chip, V3DWIDEFOUR=$wide"; grep FAILED "$work/$name.txt" | head -8; tail -1 "$work/$name.log"; failed=1; }
done
[ $failed = 0 ] && echo "fours: ok" || { echo "fours: FAILED"; exit 1; }
