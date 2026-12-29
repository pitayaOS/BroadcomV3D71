#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# itself.sh <soft.dylib>: passes that sample the picture they draw into and then draw over what was read (tools/itself.m), three ways. Some 10 s
set -euo pipefail
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/itself.XXXXXX")"; trap 'rm -rf "$work"' EXIT
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal -o "$work/itself" tools/itself.m
code=0
for way in X=1 "V3DCOPIED=0 V3DJOINED=0" "V3DCOPIED=2 V3DJOINED=1 V3DWAITS=3"; do
    read -r -a set <<< "$way"; echo "-- $way"
    env "${set[@]}" V3DSTALE=5a V3DCACHE= V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/itself" 2> "$work/log" || code=1
done
[ $code = 0 ] && echo "itself: ok, three ways" || { echo "itself: FAILED"; exit 1; }
