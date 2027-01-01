#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# moves.sh <soft.dylib>: programs' own pictures by the GPU's copy unit in software: every pixel as this Mac has it, a unit that fails, and planted mistakes that must be found
cd "$(dirname "$0")/.." || exit 1; soft="$PWD/${1:-build/soft/soft.dylib}"; [ -f "$soft" ] || soft="$1"; mkdir -p build/moves
xcrun metal -mmacosx-version-min=26.0 -o build/moves/moves.metallib tools/moves.metal && xcrun clang -arch arm64 -mmacosx-version-min=26.0 -fobjc-arc -fmodules -Wall -Wextra -Werror \
    -framework Metal -framework IOSurface -framework Foundation -o build/moves/moves tools/moves.m || { echo "moves: FAILED: not built"; exit 1; }
told="$(mktemp -d "${TMPDIR:-/tmp}/moves.XXXXXX")" || exit 1
trap 'rm -rf "$told"' EXIT
# <what> <copies by the unit at least, or =so many> <ok or FAILED> <V3DSOFTMOVES> <V3DMOVES> <moves' arguments>
one() {
    local out units; out="$(env V3DSOFTMOVES="$4" V3DMOVES="$5" V3DLOG=1 V3DCACHE= V3DBUNDLE="$PWD/build/BroadcomV3D71MTLDriver.bundle" DYLD_INSERT_LIBRARIES="$soft" build/moves/moves "${@:6}" 2>&1)"
    units="$(sed -n 's/^soft: \([0-9]*\) copies by the unit/\1/p' <<< "$out")"
    if case "$2" in "="*) [ "=${units:-0}" = "$2" ] ;; *) [ "${units:-0}" -ge "$2" ] ;; esac && ! grep -q "refused for their shape" <<< "$out" && grep -q "^moves: $3" <<< "$out" && grep -q "^soft: .* 0 failed" <<< "$out"; then echo "ok  $1: ${units:-0} by the unit"; else echo "BAD $1: ${units:-0} by the unit: $(grep "^moves" <<< "$out")"; fi > "$told/$4-$5-${6:-}${V3DOWNMEMORY:+-own}${V3DFILL:+-fill$V3DFILL}"
}
one "all by the CPU" 0 ok 1 0 &
one "from 64 KB on" 128 ok 1 65536 &
one "from 1 MB on, as it is" 60 ok 1 1 &
V3DOWNMEMORY=1 one "from 64 KB on, in memory of the plug-in's own" 128 ok 1 65536 &
one "a unit that fails in the middle of its second" =1 ok 2 65536 & wait
# (a surface that is only sampled gets an address for the GPU since the GPU copies it by a pass: V3DFILL=0 is without that)
V3DFILL=0 one "edges: the unit's two and no other" =2 ok 1 1 edges &
one "edges, and surfaces by a pass of the GPU" =2 ok 1 1 edges &
one "planted: one order for the other" 1 FAILED 3 65536 &
one "planted: rows a pixel short" 1 FAILED 4 65536 &
one "planted: too few rows of blocks" 1 FAILED 5 65536 & wait
one "planted: says that it is through in the middle" 1 FAILED 6 65536 &
wait
cat "$told"/*
[ "$(cat "$told"/* | grep -c "^ok")" = 11 ] && echo "moves: ok" || { echo "moves: FAILED"; exit 1; }
