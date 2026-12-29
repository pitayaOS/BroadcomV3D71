#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# writtenlists.sh <soft.dylib>: lists of draws and of dispatches that functions write (tools/writtenlists.m), by our plug-in on the V3D in software, for both chips: the same
# pixels and numbers as when the program encodes them itself, and an error with a reason for what cannot be done. Once with functions compiled for macOS 26 and once
# with functions for macOS 13, whose calls that name a buffer have an argument less.
#
set -euo pipefail; cd "$(dirname "$0")/.."; [ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/writtenlists; mkdir -p "$work"; failed=0
xcrun -sdk macosx metal -std=metal4.0 -mmacosx-version-min=26.0 -o "$work/writtenlists.metallib" tools/writtenlists.metal
xcrun -sdk macosx metal -std=metal3.0 -mmacosx-version-min=13.0 -o "$work/old.metallib" tools/writtenlists.metal
xcrun clang -fobjc-arc -O1 -g -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/writtenlists.m -o "$work/writtenlists"
for run in 10 7 10.old 7.old; do
    chip="${run%.old}"; with=("$work/writtenlists.metallib"); [ "$chip" = "$run" ] || with=("$work/old.metallib" old)
    env "V3DPATCH=$chip" V3DLOG=1 V3DCACHE= "V3DBUNDLE=${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "DYLD_INSERT_LIBRARIES=$1" "$work/writtenlists" "${with[@]}" \
        > "$work/$run.txt" 2> "$work/$run.log" || { failed=1; echo "writtenlists: FAILED: patch $run"; grep -v "checks," "$work/$run.txt" | head -20; }
done
[ $failed = 0 ] && echo "writtenlists: ok, $(tail -1 "$work/10.txt"); for macOS 13 $(tail -1 "$work/10.old.txt")" || { echo "writtenlists: FAILED"; exit 1; }
