#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# dropped.sh <soft.dylib>: tools/dropped.m with the V3D in software, four ways side by side: by itself, with passes neither joined nor waiting, with both forced, and with rows that are owed wherever they can be
set -euo pipefail
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/dropped.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun clang -O1 -fobjc-arc -fmodules -Wall -framework Foundation -framework Metal -framework IOSurface -o "$work/dropped" tools/dropped.m
one() { # <name> <setting>... (perl is the system's, which loses DYLD_INSERT_LIBRARIES: so it is set in there)
    local name="$1" code=0; shift
    env "$@" V3DSTALE=5a V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" perl -e '$ENV{DYLD_INSERT_LIBRARIES} = shift; alarm 300; exec @ARGV' "$soft" "$work/dropped" > "$work/$name.txt" 2> "$work/$name.log" || code=$?
    { grep WRONG "$work/$name.txt" || true; } | head -5
    echo "$name: exit $code: $(tail -1 "$work/$name.txt")"
    [ $code = 0 ] || touch "$work/bad"
}
one plain X=1 & one off V3DCOPIED=0 V3DJOINED=0 V3DWAITS=0 & one forced V3DCOPIED=2 V3DJOINED=1 V3DWAITS=3 & one owed V3DROWS=2 V3DSTRAIGHT=2 & wait
[ ! -e "$work/bad" ] && echo "dropped: ok, four ways" || { echo "dropped: FAILED ($work)"; exit 1; }
