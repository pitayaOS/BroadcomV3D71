#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# zeros.sh <soft.dylib>: atomics whose numbers are often zero (tools/zeros.metal) by our plug-in on the V3D in software, all of them done, and without those that change nothing
# (the default; V3DC_ZEROS_AS_WRITTEN takes it away), for both chips: the same results as this Mac's GPU, and only the kernels called out_... have another program.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/zeros; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/zeros.metallib" tools/zeros.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/loops.m -o "$work/loops"
"$work/loops" "$work/zeros.metallib" > "$work/here.txt"
without=$((1055351 | 1 << 21)) with=1055351 failed=0
for chip in 10 7; do for allow in $without $with; do
    mkdir -p "$work/$chip.$allow"
    ways=("V3DALLOW=$allow" "V3DPATCH=$chip" V3DLOG=1 V3DCACHE= "V3DBUNDLE=${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "DYLD_INSERT_LIBRARIES=$1")
    env "${ways[@]}" "$work/loops" "$work/zeros.metallib" > "$work/$chip.$allow.txt" 2> "$work/$chip.$allow.log" || true
    env "${ways[@]}" LOOPS=9 V3DBASE=0x1000 "V3DLISTS=$work/$chip.$allow" "$work/loops" "$work/zeros.metallib" > /dev/null 2>&1 || true # one job for each, whose program is compared
    diff "$work/here.txt" "$work/$chip.$allow.txt" > "$work/$chip.$allow.diff" || { echo "zeros: FAILED: other results than this Mac's GPU, patch $chip, $allow"; head -6 "$work/$chip.$allow.diff"; failed=1; }
done; done
program() { grep -m1 "^@" "$1"; } # (it is the first memory in a job's file)
names=(); while IFS= read -r name; do names+=("$name"); done < <(cut -d' ' -f1 "$work/here.txt" | uniq)
[ "${#names[@]}" = 16 ] || { echo "zeros: FAILED: not all 16 kernels ran"; failed=1; }
for chip in 10 7; do for k in "${!names[@]}"; do
    job="$(printf 'compute-%03d.txt' "$k")"
    program "$work/$chip.$without/$job" > "$work/one.txt"; program "$work/$chip.$with/$job" > "$work/other.txt"
    cmp -s "$work/one.txt" "$work/other.txt" && same=in || same=out
    case "${names[$k]}" in ${same}_*) ;; *) echo "zeros: FAILED: ${names[$k]}: $([ $same = out ] && echo another || echo the same) program without the zeros, patch $chip"; failed=1 ;; esac
done; done
[ $failed = 0 ] && echo "zeros: ok, ${#names[@]} kernels" || { echo "zeros: FAILED"; exit 1; }
