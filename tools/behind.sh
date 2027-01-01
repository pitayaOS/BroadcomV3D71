#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# behind.sh <soft.dylib>: tools/behind.m with the V3D in software: a surface is in use from the commit of who reads it on, whatever that waits for. Seconds.
set -euo pipefail
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/behind.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun clang -O1 -fobjc-arc -fmodules -Wall -framework Foundation -framework Metal -framework IOSurface -o "$work/behind" tools/behind.m
V3DSOFTCACHES=1 V3DSTALE=5a V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/behind" 2> "$work/log.txt" || { echo "behind: FAILED ($work)"; exit 1; }
