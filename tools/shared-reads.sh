#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# shared-reads.sh <soft.dylib>: words of buffers that all lanes share (tools/shared-reads.metal) by our plug-in on the V3D in software, by lookups and in the stream of uniforms
# (V3DC_STREAMS), for both chips: the same results as this Mac's GPU, and only the kernels called may_... have another program. After tools/loops.sh, which builds the program.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/shared-reads; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/reads.metallib" tools/shared-reads.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/loops.m -o "$work/loops"
"$work/loops" "$work/reads.metallib" > "$work/here.txt"
without=6775 with=$((6775 | 1 << 20)) failed=0
for chip in 10 7; do for allow in $without $with; do
    mkdir -p "$work/$chip.$allow"
    ways=("V3DALLOW=$allow" "V3DPATCH=$chip" V3DLOG=1 V3DCACHE= "V3DBUNDLE=${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "DYLD_INSERT_LIBRARIES=$1")
    env "${ways[@]}" "$work/loops" "$work/reads.metallib" > "$work/$chip.$allow.txt" 2> "$work/$chip.$allow.log" || true
    env -u V3DKNOWNNOW "${ways[@]}" LOOPS=9 V3DBASE=0x1000 "V3DLISTS=$work/$chip.$allow" "$work/loops" "$work/reads.metallib" > /dev/null 2>&1 || true # one job for each, whose program is compared: the one for any arguments, for with a known count no loop may be left, and other reads may go through the stream
    diff "$work/here.txt" "$work/$chip.$allow.txt" > "$work/$chip.$allow.diff" || { echo "shared-reads: FAILED: other results than this Mac's GPU, patch $chip, $allow"; head -6 "$work/$chip.$allow.diff"; failed=1; }
done; done
program() { grep -m1 "^@" "$1"; } # (it is the first memory in a job's file)
names=(); while IFS= read -r name; do names+=("$name"); done < <(cut -d' ' -f1 "$work/here.txt" | uniq)
[ "${#names[@]}" = 31 ] || { echo "shared-reads: FAILED: not all 31 kernels ran"; failed=1; }
for chip in 10 7; do for k in "${!names[@]}"; do
    job="$(printf 'compute-%03d.txt' "$k")"
    program "$work/$chip.$without/$job" > "$work/one.txt"; program "$work/$chip.$with/$job" > "$work/other.txt"
    cmp -s "$work/one.txt" "$work/other.txt" && same=not || same=may
    case "${names[$k]}" in ${same}_*|any_*) ;; *) echo "shared-reads: FAILED: ${names[$k]}: $([ $same = may ] && echo another || echo the same) program with the stream, patch $chip"; failed=1 ;; esac
done; done
[ $failed = 0 ] && echo "shared-reads: ok, ${#names[@]} kernels" || { echo "shared-reads: FAILED"; exit 1; }
