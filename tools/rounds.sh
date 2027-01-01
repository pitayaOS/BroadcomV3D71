#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# rounds.sh <soft.dylib>: loops that are too long for the registers when written out in whole (tools/rounds.metal, by the program of tools/loops.m) by our plug-in on the V3D in software,
# for both chips: the same results as this Mac's GPU, and on a 7.1.10, whose vectors begin at any word, not more lookups than the list below says (with 9 rounds where nobody knows how many).
#
export V3DQUICK=0 # (the lookups of the best program are counted, and not those of the first one: tools/quick.sh)
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/rounds; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/rounds.metallib" tools/rounds.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/loops.m -o "$work/loops"
"$work/loops" "$work/rounds.metallib" > "$work/here.txt"
names=(); while IFS= read -r name; do names+=("$name"); done < <(cut -d' ' -f1 "$work/here.txt" | uniq)
failed=0 said=""
most="short_three_at_most 18, any_pair 116, any_pair_left 44, any_pair_asked 23, any_ends_early 123, any_stores_16 55, any_twelve_16 115, any_twice 273, any_unknown 24, any_wrapped_17 21, fewer_eight_16 35, fewer_eight_21 48,
fewer_four_16 27, fewer_four_18 31, fewer_four_19 32, fewer_four_31 50, fewer_own4_16 20, fewer_number_own 23, fewer_number_lines 35,
any_number_below 67, any_number_from 83, any_number_one 35, any_number_over 35, any_ring 83, any_most_up 6, any_most_down 39, any_most_steps 43, any_most_wraps 3, any_most_behind 28, any_most_carried 33, any_most_chosen 32, any_most_unknown 32, any_magic_small 33, any_magic_places 3, any_magic_large 9, any_magic_none 3, any_magic_short 3"
for chip in 10 7; do
    mkdir -p "$work/$chip"
    ways=("V3DPATCH=$chip" V3DLOG=1 V3DCACHE= "V3DBUNDLE=${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "DYLD_INSERT_LIBRARIES=$1")
    env "${ways[@]}" "$work/loops" "$work/rounds.metallib" > "$work/$chip.txt" 2> "$work/$chip.log" || true
    env -u V3DKNOWNNOW "${ways[@]}" LOOPS=9 V3DBASE=0x1000 "V3DLISTS=$work/$chip" "$work/loops" "$work/rounds.metallib" > /dev/null 2>&1 || true
    diff "$work/here.txt" "$work/$chip.txt" > "$work/$chip.diff" || { echo "rounds: FAILED: other results than this Mac's GPU, patch $chip"; head -6 "$work/$chip.diff"; failed=1; }
    for k in "${!names[@]}"; do
        n="$(QPURUN_STEPS=1 build/qpu-run sim. "$work/$chip/$(printf 'compute-%03d.txt' "$k")" 2>&1 | sed -nE 's/.*for each 16 threads.* and ([0-9.]+) lookups.*/\1/p' | tail -1)"
        said+="${names[$k]} $chip ${n:-none}"$'\n'
        [ $chip = 10 ] || continue
        limit="$(tr ',' '\n' <<< "$most" | awk -v name="${names[$k]}" '$1 == name { print $2 }')"
        awk -v n="${n:-9999}" -v m="${limit:-0}" 'BEGIN { exit !(n <= m) }' || { echo "rounds: FAILED: ${names[$k]}: ${n:-no} lookups, more than ${limit:-(not in the list)}"; failed=1; }
    done
done
printf '%s' "$said" > "$work/lookups.txt"
# (82 instructions; 140 with a group of four rounds that never comes)
long="$(sed -nE 's/.*the kernel short_three_at_most for .*: ([0-9]+) instructions.*/\1/p' "$work/10.log" | head -1)"
[ "${long:-9999}" -le 90 ] || { echo "rounds: FAILED: short_three_at_most has ${long:-no} instructions, more than 90"; failed=1; }
[ "${#names[@]}" = 37 ] || { echo "rounds: FAILED: not all 37 kernels ran"; failed=1; }
[ $failed = 0 ] && echo "rounds: ok, ${#names[@]} kernels" || { echo "rounds: FAILED"; exit 1; }
