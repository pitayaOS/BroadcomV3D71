#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# pool.sh <soft.dylib>: whether memory that a program has let go of is gone, though the program empties no autorelease pool (tools/soft/pool.m), on our plug-in with the software GPU
# (tools/soft/build.sh makes it) behind it. The program gets 200 MB in all, less than the cases need one after the other, and at the end none for a while: a command buffer has to say so.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,8p' "$0"; exit 2; }
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
work="$(mktemp -d "${TMPDIR:-/tmp}/pool.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -Wall -Wextra -Wno-unused-parameter -framework Foundation -framework Metal -framework MetalPerformanceShaders \
    -framework MetalPerformanceShadersGraph tools/soft/pool.m "$soft" -o "$work/pool"
export V3DCACHE="${V3DCACHE:-}" V3DMOST="${V3DMOST:-200}" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"
perl -e 'alarm 200; exec @ARGV' "$work/pool" 2> "$work/said.txt" || { grep -v "a compute pipeline\|the kernel\|a render pipeline" "$work/said.txt" | head -20; exit 1; }
