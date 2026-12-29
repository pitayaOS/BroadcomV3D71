#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# roots.sh <soft.dylib>: tools/roots.metal by our plug-in on the V3D in software, with and without divisions by roots (V3DC_DIVISIONS_AS_WRITTEN), for both chips:
# the same results as this Mac's GPU, and those called fewer_... with fewer special functions (rsqrt, recip) in their loops.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/roots; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/roots.metallib" tools/roots.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/loops.m -o "$work/loops"
"$work/loops" "$work/roots.metallib" > "$work/here.txt"
joined=1055351 written=$((1055351 | 1 << 15)) failed=0
for chip in 10 7; do for allow in $joined $written; do
    env "V3DALLOW=$allow" "V3DPATCH=$chip" V3DLOG=1 V3DCACHE= "V3DBUNDLE=${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "DYLD_INSERT_LIBRARIES=$1" "$work/loops" "$work/roots.metallib" \
        > "$work/$chip.$allow.txt" 2> "$work/$chip.$allow.log" || true
    diff "$work/here.txt" "$work/$chip.$allow.txt" > "$work/$chip.$allow.diff" || { echo "roots: FAILED: other results than this Mac's GPU, patch $chip, $allow"; head -6 "$work/$chip.$allow.diff"; failed=1; }
done; done
names=(); while IFS= read -r name; do names+=("$name"); done < <(cut -d' ' -f1 "$work/here.txt" | uniq)
[ "${#names[@]}" = 8 ] || { echo "roots: FAILED: not all 8 kernels ran"; failed=1; }
special() { # <chip> <allowed> <number>: how many special functions 16 threads carry out
    build/qpu-run sim. "$work/$1.$2/$(printf 'compute-%03d.txt' "$3")" 2>&1 | awk '$1 + 0 > 0 && / (rsqrt|recip) / { n += $1 } END { print n + 0 }'
}
export QPURUN_STEPS=2
for chip in 10 7; do for allow in $joined $written; do
    mkdir -p "$work/$chip.$allow"
    env -u V3DKNOWNNOW "V3DALLOW=$allow" "V3DPATCH=$chip" V3DLOG=1 V3DCACHE= "V3DBUNDLE=${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "DYLD_INSERT_LIBRARIES=$1" LOOPS=9 V3DBASE=0x1000 "V3DLISTS=$work/$chip.$allow" \
        "$work/loops" "$work/roots.metallib" > /dev/null 2>&1 || true
done; done
for chip in 10 7; do for k in "${!names[@]}"; do
    a="$(special "$chip" $joined "$k")" b="$(special "$chip" $written "$k")" name="${names[$k]}"
    [ "$chip" = 7 ] || echo "$name $a $b"
    case "$name" in
    fewer_*) awk "BEGIN { exit !($a < $b) }" ;;
    *) awk "BEGIN { exit !($a == $b) }" ;;
    esac || echo "roots: FAILED: $name: $a special functions, $b as written, patch $chip"
done; done > "$work/lengths.txt"
[ $failed = 0 ] && ! grep -q FAILED "$work/lengths.txt" && echo "roots: ok, ${#names[@]} kernels" || { grep FAILED "$work/lengths.txt" || true; echo "roots: FAILED"; exit 1; }
