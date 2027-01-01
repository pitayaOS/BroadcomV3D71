#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# looksat.sh <soft.dylib>: tools/looksat.m with the V3D in software, which does not see the processor's caches: what the driver looks at right after a job wrote it, in the program's own memory. Once more with
# all functions compiled for what their buffers hold. PLANTED=1: with caches that forget nothing when they are flushed, which most cases have to show. Seconds.
set -euo pipefail
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/looksat.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun clang -O1 -fobjc-arc -fmodules -Wall -framework Foundation -framework Metal -o "$work/looksat" tools/looksat.m
export V3DSTALE=5a V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"
code=0
V3DSOFTCACHES=$((${PLANTED:-0} + 1)) DYLD_INSERT_LIBRARIES="$soft" "$work/looksat" 2> "$work/log.txt" || code=1
V3DKEYED=1 V3DSOFTCACHES=$((${PLANTED:-0} + 1)) DYLD_INSERT_LIBRARIES="$soft" "$work/looksat" 2> "$work/keyed.txt" || code=1
[ $code = 0 ] || { echo "looksat: FAILED ($work)"; exit 1; }
