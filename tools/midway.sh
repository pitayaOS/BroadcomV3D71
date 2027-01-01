#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# midway.sh <soft.dylib>: tools/midway.m with the V3D in software, which does not see the processor's caches: a program that works with memory while a command buffer that has it waits in its middle.
# PLANTED=1: with caches that forget nothing when they are flushed, which it has to see. Seconds.
set -euo pipefail
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/midway.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun clang -O1 -fobjc-arc -fmodules -Wall -framework Foundation -framework Metal -framework IOSurface -o "$work/midway" tools/midway.m
V3DSOFTCACHES=$((${PLANTED:-0} + 1)) V3DSTALE=5a V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/midway" 2> "$work/log.txt" || { echo "midway: FAILED ($work)"; exit 1; }
