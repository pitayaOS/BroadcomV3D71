#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# loops.sh <soft.dylib>: loops in many shapes (tools/loops.metal) by our plug-in on the V3D in software, for both chips and also with a program for the arguments that are there
# (V3DKNOWNNOW), beside this Mac's GPU: whole numbers, so the same results. The compiler puts rounds together and reads what they share in one go, and has to end where the loop does.
# For a V3D: copy build/loops there and compare what loops prints with here.txt.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,8p' "$0"; exit 2; }
unset V3DKNOWNNOW V3DKNOWN
work=build/loops; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/loops.metallib" tools/loops.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/loops.m -o "$work/loops"
"$work/loops" "$work/loops.metallib" > "$work/here.txt"
run() { # <name> <what the environment has>...
    local name="$1"; shift
    env "$@" V3DLOG=1 V3DCACHE= V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/loops" "$work/loops.metallib" > "$work/$name.txt" 2> "$work/$name.log" || true
}
soft="$1"
run 10 V3DPATCH=10 & run 7 V3DPATCH=7 & run 10-known V3DPATCH=10 V3DKNOWNNOW=1 & wait
failed=0
for name in 10 7 10-known; do
    diff "$work/here.txt" "$work/$name.txt" > "$work/$name.diff" || { echo "loops: FAILED, $name: $(grep -c '^>' "$work/$name.diff") lines are others"; grep '^>' "$work/$name.diff" | head -8; failed=1; }
done
grep -q FAILED "$work/here.txt" && failed=1
[ $failed = 0 ] && echo "loops: ok, $(grep -c . "$work/here.txt") loops as with this Mac's GPU, three times" || { echo "loops: FAILED"; exit 1; }
