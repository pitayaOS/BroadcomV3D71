#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# columns.sh <soft.dylib>: tools/columns.metal by our plug-in on the V3D in software, with rows and columns taken from their parts and as the functions are written (V3DC_DIVISIONS_AS_WRITTEN), for both chips:
# the same results as this Mac's GPU, and those called fewer_... in fewer instructions. And what the compiler finds out about some more, by tools/reach.c.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/columns; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/columns.metallib" tools/columns.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/loops.m -o "$work/loops"
"$work/loops" "$work/columns.metallib" > "$work/here.txt"
joined=1055351 written=$((1055351 | 1 << 15)) failed=0
for chip in 10 7; do for allow in $joined $written; do
    env "V3DALLOW=$allow" "V3DPATCH=$chip" V3DLOG=1 V3DCACHE= "V3DBUNDLE=${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "DYLD_INSERT_LIBRARIES=$1" "$work/loops" "$work/columns.metallib" \
        > "$work/$chip.$allow.txt" 2> "$work/$chip.$allow.log" || true
    diff "$work/here.txt" "$work/$chip.$allow.txt" > "$work/$chip.$allow.diff" || { echo "columns: FAILED: other results than this Mac's GPU, patch $chip, $allow"; head -6 "$work/$chip.$allow.diff"; failed=1; }
done; done
names=(); while IFS= read -r name; do names+=("$name"); done < <(cut -d' ' -f1 "$work/here.txt" | uniq)
[ "${#names[@]}" = 47 ] || { echo "columns: FAILED: not all 47 kernels ran"; failed=1; }
length() { sed -nE "s/.*the kernel $1 for threadgroups.*: ([0-9]+) instructions.*/\1/p" "$work/$2.log" | head -1; } # (the first program, for any arguments)
long="$(sed -nE 's/.*the kernel ([a-z_0-9]+) for threadgroups.*, ([0-9]{4,}) ms.*/\1: \2 ms/p' "$work"/*.log | sort -u)" # none takes a second
[ -z "$long" ] || { echo "columns: FAILED: so long to compile: $long"; failed=1; }
for chip in 10 7; do for name in "${names[@]}"; do
    a="$(length "$name" "$chip.$joined")" b="$(length "$name" "$chip.$written")"
    [ "$chip" = 7 ] || echo "$name ${a:-none} $b"
    case "$name" in
    fewer_*) [ "${a:-9999}" -lt "${b:-0}" ] ;;
    right_*) [ -n "$a" ] ;;
    *) [ "${a:-9999}" -le "${b:-0}" ] ;;
    esac || { echo "columns: FAILED: $name: ${a:-no} instructions, as written ${b:-none}, patch $chip"; failed=1; }
done; done > "$work/lengths.txt"
: "${V3DBUNDLE:=$PWD/build/BroadcomV3D71MTLDriver.bundle}"; mkdir -p "$work/reach"
xcrun metal -w -std=metal3.2 -mmacosx-version-min=26.0 -o "$work/reach.metallib" tools/reach.metal && python3 tools/metallib.py "$work/reach.metallib" "$work/reach" > /dev/null
xcrun clang -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -Icompiler tools/reach.c -o "$work/reach.out"
"$work/reach.out" "$V3DBUNDLE/Contents/Frameworks/libBroadcomV3D71Compiler.dylib" "$work/reach"/{at,most}_*.bc || failed=1
[ $failed = 0 ] && ! grep -q FAILED "$work/lengths.txt" && echo "columns: ok, ${#names[@]} kernels" || { grep FAILED "$work/lengths.txt" || true; echo "columns: FAILED"; exit 1; }
