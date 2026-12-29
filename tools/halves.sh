#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# halves.sh <soft.dylib>: half floats in threadgroup memory (tools/halves.m) by our plug-in on the V3D in software, as halves (the default) and as the function is written
# (V3DC_HALVES_AS_WRITTEN), for both chips: the same results, bit for bit, and only the kernels called may_... have another program. For a V3D: copy build/halves there and run
# halves with the metallib, once with V3DALLOW=1055351 and once with 1055607: the same lines.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,9p' "$0"; exit 2; }
work=build/halves; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/halves.metallib" tools/halves.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/halves.m -o "$work/halves"
for chip in 10 7; do for allow in 1055351 1055607; do
    mkdir -p "$work/$chip.$allow"
    V3DLISTS="$work/$chip.$allow" V3DBASE=0x1000 V3DALLOW=$allow V3DPATCH=$chip V3DLOG=1 V3DCACHE= V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$1" "$work/halves" "$work/halves.metallib" \
        > "$work/$chip.$allow.txt" 2> "$work/$chip.$allow.log" || true
done; done
program() { grep -m1 "^@" "$1"; } # (it is the first memory in a job's file)
failed=0
for chip in 10 7; do
    tail -1 "$work/$chip.1055351.txt"
    grep -q '^halves: ok' "$work/$chip.1055351.txt" || { echo "halves: FAILED on patch $chip"; cat "$work/$chip.1055351.txt"; failed=1; }
    diff "$work/$chip.1055351.txt" "$work/$chip.1055607.txt" || { echo "halves: FAILED: other results as halves, patch $chip"; failed=1; }
    # which programs are others, by the jobs as they were recorded: the kernels run in the order of their names
    names=($(sed -nE 's/^((may|not)_[a-z_]*) .*/\1/p' "$work/$chip.1055351.txt"))
    [ "${#names[@]}" = 13 ] || { echo "halves: FAILED: not all 13 kernels ran"; failed=1; }
    for k in "${!names[@]}"; do
        job="$(printf 'compute-%03d.txt' "$k")"
        program "$work/$chip.1055351/$job" > "$work/one.txt"; program "$work/$chip.1055607/$job" > "$work/other.txt"
        cmp -s "$work/one.txt" "$work/other.txt" && same=not || same=may
        case "${names[$k]}" in ${same}_*) ;; *) echo "halves: FAILED: ${names[$k]}: $([ $same = may ] && echo another || echo the same) program as halves, patch $chip"; failed=1 ;; esac
    done
done
[ $failed = 0 ] && echo "halves: ok" || { echo "halves: FAILED"; exit 1; }
