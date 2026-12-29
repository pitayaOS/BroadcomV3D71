#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# narrow.sh <soft.dylib>: bytes and 16-bit numbers beside each other (tools/narrow.metal, tools/narrow.m) by our plug-in on the V3D in software, read together (the default) and one by
# one (V3DC_NARROW_AS_WRITTEN), for both chips: the same results as this Mac's GPU wherever the buffer is bound and ends, and fewer lookups for the kernels called row_..., bound at 4; at 1
# as many as one by one. (That a buffer bound at 1 would go wrong otherwise the software does not show: its TMU reads words at any byte. Whether a V3D's does nobody has asked.)
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,8p' "$0"; exit 2; }
work=build/narrow; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/narrow.metallib" tools/narrow.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/narrow.m -o "$work/narrow"
"$work/narrow" "$work/narrow.metallib" > "$work/here.txt"
one=$((1055351 | 1 << 22)) failed=0
ways=(V3DLOG=1 V3DCACHE= "V3DBUNDLE=${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "DYLD_INSERT_LIBRARIES=$1")
try() { env "${ways[@]}" "V3DPATCH=$1" "V3DALLOW=$2" "$work/narrow" "$work/narrow.metallib" > "$work/$1.$2.txt" 2> "$work/$1.$2.log" || true; }
for chip in 10 7; do for allow in 1055351 "$one"; do try "$chip" "$allow" & done; done; wait
for chip in 10 7; do for allow in 1055351 "$one"; do
    diff "$work/here.txt" "$work/$chip.$allow.txt" > "$work/$chip.$allow.diff" || { echo "narrow: FAILED: other results than this Mac's GPU, patch $chip, $allow"; head -6 "$work/$chip.$allow.diff"; failed=1; }
done; done
lookups() { # <kernel> <allowed> <bound at>
    local r; r="$(mktemp -d "$work/jobs.XXXXXX")"
    env "${ways[@]}" V3DPATCH=10 "V3DALLOW=$2" "NARROW=$1" "NARROWAT=$3" V3DBASE=0x1000 "V3DLISTS=$r" "$work/narrow" "$work/narrow.metallib" > /dev/null 2>&1 || true
    QPURUN_STEPS=1 build/qpu-run sim. "$r"/compute-*.txt 2>&1 | sed -nE 's/.*for each 16 threads.* and ([0-9.]+) lookups.*/\1/p' | tail -1
}
count() { echo "$1 $(lookups "$1" 1055351 4) $(lookups "$1" "$one" 4) $(lookups "$1" 1055351 1)" > "$work/count.$1"; }
names=(); while IFS= read -r name; do names+=("$name"); done < <(cut -d' ' -f1 "$work/here.txt" | uniq)
for k in "${!names[@]}"; do count "${names[$k]}" & [ $((k % 8)) != 7 ] || wait; done; wait
for name in "${names[@]}"; do
    read -r _ together alone odd < "$work/count.$name" || true
    case "$name" in *short* | *halves* | *bayer*) odd="$alone" ;; esac # (never bound at 1)
    said="$name: ${together:-none} lookups, one by one ${alone:-none}, bound at 1 ${odd:-none}"
    echo "$said"
    case "$name" in row_*) ok=$(awk -v a="${together:-9999}" -v b="${alone:-0}" -v c="${odd:-0}" 'BEGIN { print (a < b && c == b) }') ;; *) [ "${together:-x}" = "${alone:-y}" ] && ok=1 || ok=0 ;; esac
    [ "$ok" = 1 ] || { echo "narrow: FAILED: $said"; failed=1; }
done
[ $failed = 0 ] && echo "narrow: ok, ${#names[@]} kernels" || { echo "narrow: FAILED"; exit 1; }
