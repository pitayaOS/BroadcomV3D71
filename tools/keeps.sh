#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# keeps.sh <soft.dylib>: tools/keeps.metal by our plug-in on the V3D in software, with and without what the lanes have written themselves kept (V3DC_TABLES_AS_WRITTEN), for both chips:
# the same results as this Mac's GPU, with fewer lookups for those called none_... and fewer_..., and as many for those called same_...
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/keeps; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/keeps.metallib" tools/keeps.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/loops.m -o "$work/loops"
"$work/loops" "$work/keeps.metallib" > "$work/here.txt"
joined=1055351 written=$((1055351 | 1 << 13)) failed=0
for chip in 10 7; do for allow in $joined $written; do
    env "V3DALLOW=$allow" "V3DPATCH=$chip" V3DLOG=1 V3DCACHE= "V3DBUNDLE=${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "DYLD_INSERT_LIBRARIES=$1" "$work/loops" "$work/keeps.metallib" \
        > "$work/$chip.$allow.txt" 2> "$work/$chip.$allow.log" || true
    diff "$work/here.txt" "$work/$chip.$allow.txt" > "$work/$chip.$allow.diff" || { echo "keeps: FAILED: other results than this Mac's GPU, patch $chip, $allow"; head -6 "$work/$chip.$allow.diff"; failed=1; }
done; done
names=(); while IFS= read -r name; do names+=("$name"); done < <(cut -d' ' -f1 "$work/here.txt" | uniq)
[ "${#names[@]}" = 16 ] || { echo "keeps: FAILED: not all 16 kernels ran"; failed=1; }
lookups() { # <chip> <allowed> <number>: how many lookups 16 threads make
    build/qpu-run sim. "$work/$1.$2/$(printf 'compute-%03d.txt' "$3")" 2>&1 | sed -n 's/.* instructions and \([0-9.]*\) lookups.*/\1/p'
}
export QPURUN_STEPS=1
for chip in 10 7; do for allow in $joined $written; do
    mkdir -p "$work/$chip.$allow"
    env -u V3DKNOWNNOW "V3DALLOW=$allow" "V3DPATCH=$chip" V3DLOG=1 V3DCACHE= "V3DBUNDLE=${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "DYLD_INSERT_LIBRARIES=$1" LOOPS=9 V3DBASE=0x1000 "V3DLISTS=$work/$chip.$allow" \
        "$work/loops" "$work/keeps.metallib" > /dev/null 2>&1 || true
done; done
for chip in 10 7; do for k in "${!names[@]}"; do
    a="$(lookups "$chip" $joined "$k")" b="$(lookups "$chip" $written "$k")" name="${names[$k]}"
    [ "$chip" = 7 ] || echo "$name $a $b"
    case "$name" in
    none_* | fewer_*) awk "BEGIN { exit !($a < $b) }" ;;
    *) awk "BEGIN { exit !($a == $b) }" ;;
    esac || echo "keeps: FAILED: $name: $a lookups, $b as written, patch $chip"
done; done > "$work/lengths.txt"
[ $failed = 0 ] && ! grep -q FAILED "$work/lengths.txt" && echo "keeps: ok, ${#names[@]} kernels" || { grep FAILED "$work/lengths.txt" || true; echo "keeps: FAILED"; exit 1; }
