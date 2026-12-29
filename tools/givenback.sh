#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# givenback.sh <soft.dylib>: tools/givenback.m with the V3D in software: by itself, with passes neither joined nor waiting, and with both forced
set -euo pipefail
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; cd "$(dirname "$0")/.."
mkdir -p build/givenback
xcrun clang -O2 -fobjc-arc -framework Foundation -framework Metal -o build/givenback/givenback tools/givenback.m
code=0
for way in "GIVENBACK=plain" "V3DCOPIED=0 V3DJOINED=0 V3DWAITS=0" "V3DCOPIED=2 V3DJOINED=1 V3DWAITS=3"; do
    read -r -a set <<< "$way"
    echo "-- $way"
    env "${set[@]}" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" build/givenback/givenback || code=1
done
[ $code = 0 ] && echo "givenback: ok, three ways" || { echo "givenback: WRONG"; exit 1; }
