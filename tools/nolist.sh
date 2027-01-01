#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# nolist.sh <soft.dylib>: tools/nolist.m with the V3D in software: no memory for a list of commands that functions write. The program is told, and no job of the GPU's fails. Seconds.
set -euo pipefail
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/nolist.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun clang -O1 -fobjc-arc -fmodules -Wall -framework Foundation -framework Metal -o "$work/nolist" tools/nolist.m
V3DSTALE=5a V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/nolist" 2> "$work/log.txt" || { echo "nolist: FAILED ($work)"; exit 1; }
grep -q "^soft: .* jobs, 0 failed" "$work/log.txt" || { echo "nolist: FAILED: $(tail -1 "$work/log.txt") ($work)"; exit 1; }
