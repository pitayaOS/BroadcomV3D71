#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# nextto.sh <soft.dylib>: tools/nextto.m with the V3D in software, which gives out the lowest address that is free, as the kext does, and does not see the processor's caches: commands of lists that get the buffer
# right behind the one that they had. Seconds.
set -euo pipefail
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/nextto.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun clang -O1 -fobjc-arc -fmodules -Wall -framework Foundation -framework Metal -o "$work/nextto" tools/nextto.m
V3DSOFTAGAIN=1 V3DSOFTCACHES=1 V3DSTALE=5a V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/nextto" 2> "$work/log.txt" || { echo "nextto: FAILED ($work)"; exit 1; }
