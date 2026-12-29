#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# holes.sh <soft.dylib>: words with one or two between them that nobody asked for (tools/holes.metal, by the program of tools/loops.m) by our plug-in on the V3D in software, for both
# chips: the same results as this Mac's GPU, and as many lookups as the list below says: one for both sides of a hole where the chip can.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/holes; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/holes.metallib" tools/holes.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/loops.m -o "$work/loops"
"$work/loops" "$work/holes.metallib" > "$work/here.txt"
# lookups of the threadgroup with 9 rounds, stores too, 7.1.10 and 7.1.7
want="one_beside 10 2.0, one_beside 7 2.0, one_cross 10 2.0, one_cross 7 2.0, one_fields 10 2.0, one_fields 7 2.0,
one_floats 10 2.0, one_floats 7 2.0, one_in_loop 10 4.0, one_in_loop 7 4.0, one_own 10 4.0, one_own 7 4.0,
one_pair 10 2.0, one_pair 7 2.0, one_wide 10 2.0, one_wide 7 2.0, one_written 10 3.0, one_written 7 3.0,
two_bytes 10 3.0, two_bytes 7 3.0, two_end_written 10 3.0, two_end_written 7 3.0, two_far 10 2.0, two_far 7 2.0,
two_volatile 10 3.0, two_volatile 7 3.0, two_waits 10 6.0, two_waits 7 6.0"
names=(); while IFS= read -r name; do names+=("$name"); done < <(cut -d' ' -f1 "$work/here.txt" | uniq)
failed=0 said=""
for chip in 10 7; do
    mkdir -p "$work/$chip"
    ways=("V3DPATCH=$chip" V3DLOG=1 V3DCACHE= "V3DBUNDLE=${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "DYLD_INSERT_LIBRARIES=$1")
    env "${ways[@]}" "$work/loops" "$work/holes.metallib" > "$work/$chip.txt" 2> "$work/$chip.log" || true
    env "${ways[@]}" LOOPS=9 V3DBASE=0x1000 "V3DLISTS=$work/$chip" "$work/loops" "$work/holes.metallib" > /dev/null 2>&1 || true
    diff "$work/here.txt" "$work/$chip.txt" > "$work/$chip.diff" || { echo "holes: FAILED: other results than this Mac's GPU, patch $chip"; head -6 "$work/$chip.diff"; failed=1; }
    for k in "${!names[@]}"; do
        n="$(QPURUN_STEPS=1 build/qpu-run sim. "$work/$chip/$(printf 'compute-%03d.txt' "$k")" 2>&1 | sed -nE 's/.*for each 16 threads.* and ([0-9.]+) lookups.*/\1/p' | tail -1)"
        said+="${names[$k]} $chip ${n:-none}"$'\n'
    done
done
printf '%s' "$said" > "$work/lookups.txt"
tr ',' '\n' <<< "$want" | sed 's/^ *//; /^$/d' | sort > "$work/want.txt"; sort "$work/lookups.txt" > "$work/are.txt"
diff "$work/want.txt" "$work/are.txt" || { echo "holes: FAILED: other numbers of lookups (> is what there are)"; failed=1; }
[ $failed = 0 ] && echo "holes: ok, ${#names[@]} kernels" || { echo "holes: FAILED"; exit 1; }
