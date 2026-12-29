#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# between.sh <soft.dylib>: tools/between.metal by our plug-in on the V3D in software, with limits joined and as the functions are written (V3DC_DIVISIONS_AS_WRITTEN), for both chips:
# the same results as this Mac's GPU, and those called fewer_... in fewer instructions.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/between; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/between.metallib" tools/between.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/loops.m -o "$work/loops"
"$work/loops" "$work/between.metallib" > "$work/here.txt"
joined=1055351 written=$((1055351 | 1 << 15)) failed=0
for chip in 10 7; do for allow in $joined $written; do
    env "V3DALLOW=$allow" "V3DPATCH=$chip" V3DLOG=1 V3DCACHE= "V3DBUNDLE=${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "DYLD_INSERT_LIBRARIES=$1" "$work/loops" "$work/between.metallib" \
        > "$work/$chip.$allow.txt" 2> "$work/$chip.$allow.log" || true
    diff "$work/here.txt" "$work/$chip.$allow.txt" > "$work/$chip.$allow.diff" || { echo "between: FAILED: other results than this Mac's GPU, patch $chip, $allow"; head -6 "$work/$chip.$allow.diff"; failed=1; }
done; done
names=(); while IFS= read -r name; do names+=("$name"); done < <(cut -d' ' -f1 "$work/here.txt" | uniq)
[ "${#names[@]}" = 15 ] || { echo "between: FAILED: not all 15 kernels ran"; failed=1; }
length() { sed -nE "s/.*the kernel $1 for threadgroups.*: ([0-9]+) instructions.*/\1/p" "$work/$2.log" | head -1; } # (the first program, for any arguments)
for chip in 10 7; do for name in "${names[@]}"; do
    a="$(length "$name" "$chip.$joined")" b="$(length "$name" "$chip.$written")"
    [ "$chip" = 7 ] || echo "$name ${a:-none} $b"
    case "$name" in
    fewer_*) [ "${a:-9999}" -lt "${b:-0}" ] ;;
    *) [ "${a:-9999}" -le "${b:-0}" ] ;;
    esac || { echo "between: FAILED: $name: ${a:-no} instructions, as written ${b:-none}, patch $chip"; failed=1; }
done; done > "$work/lengths.txt"
[ $failed = 0 ] && ! grep -q FAILED "$work/lengths.txt" && echo "between: ok, ${#names[@]} kernels" || { grep FAILED "$work/lengths.txt" || true; echo "between: FAILED"; exit 1; }
