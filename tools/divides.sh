#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# divides.sh <soft.dylib>: divisions of whole numbers (tools/divides.m) by our plug-in on the V3D in software (tools/soft/build.sh makes it), beside the processor's.
# For a V3D: copy build/divides there and run it with the metallib as its argument. It takes a few seconds, and says how near that GPU's reciprocal is.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/divides; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -Itools -o "$work/divides.metallib" tools/divides.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/divides.m -o "$work/divides"
"$work/divides" "$work/divides.metallib" > "$work/here.txt" || { cat "$work/here.txt"; echo "divides: FAILED on this Mac's own GPU"; exit 1; }
V3DCACHE='' V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$1" "$work/divides" "$work/divides.metallib" 2> "$work/log.txt" | tee "$work/ours.txt" | tail -1
