#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# ownparts.sh <soft.dylib>: tools/ownparts.metal, bytes, shorts and halves in a function's own memory and the bytes of its constants, by our plug-in on the V3D in software:
# for both chips, with the general program and with one for known arguments. The numbers have to be this Mac's GPU's.
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '5,6p' "$0"; exit 2; }
work=build/ownparts; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/ownparts.metallib" tools/ownparts.metal
xcrun clang -arch arm64 -mmacosx-version-min=26.0 -fobjc-arc -fmodules -O1 -Wall -Wextra -Werror -framework Metal -framework Foundation -o "$work/loops" tools/loops.m
"$work/loops" "$work/ownparts.metallib" > "$work/here.txt"
[ "$(cut -d' ' -f1 "$work/here.txt" | sort -u | wc -l | tr -d ' ')" = 18 ] && ! grep -q FAILED "$work/here.txt" || { echo "ownparts: FAILED: this Mac did not run all 18 kernels"; exit 1; }
one() { # <chip> <known>
    env V3DPATCH="$1" ${2:+V3DKNOWNNOW=1} V3DCACHE= "V3DBUNDLE=${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "DYLD_INSERT_LIBRARIES=$soft" "$work/loops" "$work/ownparts.metallib" > "$work/$1$2.txt" 2> "$work/$1$2.err" || true
    diff "$work/here.txt" "$work/$1$2.txt" > "$work/$1$2.diff" || { echo "ownparts: FAILED: other results than this Mac's GPU, patch $1 $2"; head -6 "$work/$1$2.diff"; return 1; }
}
soft="$1"; waits=(); failed=0
for chip in 7 10; do for known in "" known; do one "$chip" "$known" & waits+=($!); done; done
for p in "${waits[@]}"; do wait "$p" || failed=1; done
[ $failed = 0 ] && echo "ownparts: ok, 18 kernels, $(wc -l < "$work/here.txt" | tr -d ' ') lines each, 2 chips, 2 ways"
exit $failed
