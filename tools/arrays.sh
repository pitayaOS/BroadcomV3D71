#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# arrays.sh <soft.dylib>: small arrays of a function's own, and loops that Mesa writes out (tools/arrays.metal), by this Mac's GPU and by our plug-in on the V3D in software
# (tools/soft/build.sh makes it): each number has to be the same.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/arrays; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/arrays.metallib" tools/arrays.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/arrays.m -o "$work/arrays"
"$work/arrays" "$work/arrays.metallib" > "$work/here.txt"
V3DCACHE='' V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$1" "$work/arrays" "$work/arrays.metallib" > "$work/ours.txt" 2> "$work/log.txt"
wrong="$(diff "$work/here.txt" "$work/ours.txt" | grep '^>' | awk '{print $2}' | sort -u | tr '\n' ' ' || true)"
[ "$(wc -l < "$work/ours.txt")" = "$(wc -l < "$work/here.txt")" ] || wrong="$wrong(lines are missing)"
[ -z "$wrong" ] || { echo "arrays: FAILED: $wrong"; exit 1; }
echo "arrays: $(cut -d' ' -f1 "$work/here.txt" | sort -u | wc -l | tr -d ' ') kernels as with this Mac's GPU"
