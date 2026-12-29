#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# turns.sh <soft.dylib>: loops that fill a table in threadgroup memory in each round (tools/turns.metal, by the program of tools/beside.m) by our plug-in on the V3D in software, for both chips: the
# same results as this Mac's GPU, for 15 sizes of threadgroups and grids that end within one; two tables for all that are called turn_, and one for those called stay_.
#
set -euo pipefail; cd "$(dirname "$0")/.."; [ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/turns; mkdir -p "$work"; failed=0
xcrun clang -mmacosx-version-min=26.0 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal tools/beside.m "$1" -o "$work/beside"
V3DREAL=1 perl -e 'alarm 60; exec @ARGV' "$work/beside" tools/turns.metal > "$work/mac.txt" 2> "$work/mac.log" || { echo "turns: FAILED: this Mac's GPU"; tail -5 "$work/mac.log"; exit 1; }
names=(); while IFS= read -r name; do names+=("$name"); done < <(cut -d' ' -f1 "$work/mac.txt" | grep _ | uniq)
for chip in 10 7; do
    V3DPATCH=$chip V3DCACHE= V3DLOG=1 V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" perl -e 'alarm 300; exec @ARGV' "$work/beside" tools/turns.metal > "$work/$chip.txt" 2> "$work/$chip.log" \
        || { echo "turns: FAILED: patch $chip ended early"; tail -3 "$work/$chip.log"; failed=1; }
    diff "$work/mac.txt" "$work/$chip.txt" > "$work/$chip.diff" || { echo "turns: FAILED: other results than this Mac's GPU, patch $chip"; head -6 "$work/$chip.diff"; failed=1; }
    for name in "${names[@]}"; do
        n="$(grep "the kernel $name for threadgroups" "$work/$chip.log" | grep -c "two tables" || true)"; echo "$name $n" >> "$work/$chip.which"
        case "$name" in turn_*) [ "$n" -ge 15 ] ;; *) [ "$n" = 0 ] ;; esac || { echo "turns: FAILED: $name has two tables in $n programs, patch $chip"; failed=1; }
    done
done
[ "${#names[@]}" = 22 ] || { echo "turns: FAILED: not all 22 kernels ran but ${#names[@]}"; failed=1; }
[ $failed = 0 ] && echo "turns: ok, ${#names[@]} kernels" || { echo "turns: FAILED"; exit 1; }
