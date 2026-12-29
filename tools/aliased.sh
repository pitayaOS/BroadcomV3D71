#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# aliased.sh <soft.dylib>: what goes with a texture of a heap, and what must not (tools/aliased.m), as the driver is and with all rows owed. Some 5 s
set -euo pipefail
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/aliased.XXXXXX")"; trap 'rm -rf "$work"' EXIT
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal -o "$work/aliased" tools/aliased.m
code=0
for way in X=1 "V3DROWS=2 V3DGIVEBACKAT=3"; do
    read -r -a set <<< "$way"; echo "-- $way"
    env "${set[@]}" V3DSTALE=5a V3DCACHE= V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/aliased" 2> "$work/log" || { code=1; tail -3 "$work/log"; }
done
[ $code = 0 ] && echo "aliased: ok, two ways" || { echo "aliased: FAILED"; exit 1; }
