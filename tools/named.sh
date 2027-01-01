#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# named.sh <soft.dylib>: tools/named.m with the V3D in software, which does not see the processor's caches: what residency sets name when a command buffer is committed, it has when it runs. Seconds.
set -euo pipefail
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/named.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun clang -O1 -fobjc-arc -fmodules -Wall -framework Foundation -framework Metal -o "$work/named" tools/named.m
V3DSOFTCACHES=1 V3DSTALE=5a V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/named" 2> "$work/log.txt" || { echo "named: FAILED ($work)"; exit 1; }
