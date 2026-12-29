#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# libraries.sh [<soft.dylib>]: functions of dynamic libraries, called by kernels and by vertex, fragment, object and mesh functions (tools/libraries/), by our plug-in on the
# V3D in software, for both chips, each beside the numbers it has to give. Without a soft.dylib by this Mac's own GPU, which shows that those numbers are Metal's.
#
set -euo pipefail; cd "$(dirname "$0")/.."; [ $# -le 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/libraries; mkdir -p "$work"; failed=0; flags=(-std=metal3.1 -mmacosx-version-min=26.0)
metal() { xcrun -sdk macosx metal "${flags[@]}" "$@"; }
metal -dynamiclib -install_name @executable_path/inner.metallib tools/libraries/inner.metal -o "$work/inner.metallib"
metal -dynamiclib -install_name @executable_path/outer.metallib tools/libraries/outer.metal "$work/inner.metallib" -o "$work/outer.metallib"
metal -dynamiclib -install_name @executable_path/other.metallib tools/libraries/other.metal -o "$work/other.metallib"
metal tools/libraries/main.metal "$work/outer.metallib" "$work/inner.metallib" -o "$work/main.metallib"
# one that names no library: what it calls is left open
metal -undefined suppress tools/libraries/main.metal -o "$work/alone.metallib"
xcrun clang -fobjc-arc -O1 -g -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/libraries/libraries.m -o "$work/libraries"
[ $# = 1 ] || { "$work/libraries"; exit; }
for chip in 10 7; do
    env "V3DPATCH=$chip" V3DLOG=1 V3DCACHE= "V3DBUNDLE=${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "DYLD_INSERT_LIBRARIES=$1" "$work/libraries" \
        > "$work/$chip.txt" 2> "$work/$chip.log" || { failed=1; echo "libraries: FAILED: patch $chip"; grep "WRONG" "$work/$chip.txt" | head -20; }
done
[ $failed = 0 ] && echo "libraries: ok, $(tail -1 "$work/10.txt")" || { echo "libraries: FAILED"; exit 1; }
