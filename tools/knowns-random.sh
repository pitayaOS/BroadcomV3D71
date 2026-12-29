#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# knowns-random.sh <soft.dylib> [<first seed> [<last> [<kernels each>]]]: kernels by chance (knowns-random.py), the general program's bits against those of the second one, once by Metal's
# fast rules and once by its safe ones. By the fast ones a few may differ: those that divide by a zero which Metal's own compiler sees, whose value is anybody's.
# After tools/knowns.sh, which builds the program. CHIP=7: for V3D 7.1.7.
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"; soft="${1:?}"; first="${2:-1}"; last="${3:-20}"; count="${4:-40}"; work="$root/build/knowns/random"; mkdir -p "$work"
export root soft count work
one() {
    local r="$work/$1.$2"; mkdir -p "$r"
    python3 -I "$root/tools/knowns-random.py" "$1" "$count" > "$r/k.metal" && xcrun metal -fmetal-math-mode="$2" -w -mmacosx-version-min=26.0 -o "$r/k.metallib" "$r/k.metal" 2> "$r/metal.txt" || { echo "$2 $1: does not compile"; return; }
    V3DKNOWNNOW=1 V3DPATCH="${CHIP:-10}" V3DCACHE= V3DBUNDLE="$root/build/BroadcomV3D71MTLDriver.bundle" DYLD_INSERT_LIBRARIES="$soft" "$root/build/knowns/knowns" "$r/k.metallib" floats > "$r/out.txt" 2> "$r/log.txt"
    grep "^same_r" "$r/out.txt" | sed "s/^/$2 $1 /"; grep -q "^kernels with floats.* $count wrong" "$r/out.txt" && echo "$2 $1: done" || echo "$2 $1: NOT RUN"
}
export -f one
for mode in fast safe; do
    seq "$first" "$last" | xargs -P 8 -I{} bash -c "one {} $mode" > "$work/$mode.txt" 2>&1
    grep -v ": done" "$work/$mode.txt"; echo "$mode: $(grep -c ': done' "$work/$mode.txt") times $count kernels, $(grep -c ' same_r' "$work/$mode.txt") differ"
done
! grep -q " same_r\|NOT RUN\|does not" "$work/safe.txt" && ! grep -q "NOT RUN\|does not" "$work/fast.txt"
