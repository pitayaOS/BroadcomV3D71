#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# places.sh <soft.dylib>: tools/places.m with the V3D in software: resources of a heap at the same place. By itself, and with rows that are owed wherever they can be, over memory full of rubbish
set -euo pipefail
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/places.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun clang -O1 -fobjc-arc -fmodules -Wall -framework Foundation -framework Metal -o "$work/places" tools/places.m
code=0
for way in "V3DSTALE=5a" "V3DSTALE=5a V3DROWS=2 V3DSTRAIGHT=2" "V3DSTALE=5a V3DCOPIED=0 V3DJOINED=0 V3DWAITS=0"; do
    read -r -a set <<< "$way"
    env "${set[@]}" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/places" 2> "$work/log.txt" || code=1
done
[ $code = 0 ] && echo "places: ok, three ways" || { echo "places: WRONG ($work)"; exit 1; }
