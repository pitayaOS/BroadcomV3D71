#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# short.sh <soft.dylib>: tools/short.m with the V3D in software, some ways side by side: each piece of the GPU's memory that eighteen kinds of work ask for is refused in turn. The program is told, or
# what it gets is right; and once there is memory again all is right. PLANTED=1: with errors that are not looked at, which has to fail.
set -euo pipefail
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/short.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun clang -O1 -g -fobjc-arc -fmodules -Wall -framework Foundation -framework Metal -framework IOSurface -o "$work/short" tools/short.m
one() { # <name> <setting>... (perl is the system's, which loses DYLD_INSERT_LIBRARIES: so it is set in there)
    local name="$1" code=0; shift
    env ${PLANTED:+SHORTMUTE=1} "$@" SHORTWHY=1 V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" perl -e '$ENV{DYLD_INSERT_LIBRARIES} = shift; alarm 280; exec @ARGV' "$soft" "$work/short" ${SCENES:-} > "$work/$name.txt" 2> "$work/$name.log" || code=$?
    { grep "WRONG\|FAILED" "$work/$name.txt" || true; } | cut -c1-300 | head -8
    echo "$name: exit $code: $(tail -1 "$work/$name.txt")"
    [ $code = 0 ] || touch "$work/bad"
}
one plain V3DSTALE=5a & one own V3DOWNMEMORY=1 V3DSOFTFILL=0 V3DCACHED=2 & one forced V3DCOPIED=2 V3DJOINED=1 V3DWAITS=3 V3DSTALE=5a & one owed V3DROWS=2 V3DSTRAIGHT=2 V3DSOFTMOVES=1 & wait
[ ! -e "$work/bad" ] && echo "short: ok, four ways" || { echo "short: FAILED ($work)"; exit 1; }
