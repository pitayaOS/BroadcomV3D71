#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# prints.sh: what functions print (os_log), against this Mac's GPU, without a Pi, and once the whole way with the software GPU: tools/prints.m says how.
# Needs tools/build-plugin.sh, tools/qpu-run.sh and tools/soft/build.sh. V3DBUNDLE: another plug-in than the one that is built
set -euo pipefail; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/prints.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir "$work/soft"
[ -f build/soft/soft.dylib ] || bash tools/soft/build.sh
xcrun metal -std=metal3.2 -mmacosx-version-min=26.0 -fmetal-enable-logging -o build/prints.metallib tools/prints.metal
xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -O1 -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -framework Foundation -framework Metal \
    -IBroadcomV3D71 -o build/prints tools/prints.m
xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -O1 -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -framework Foundation -framework Metal \
    -IBroadcomV3D71 -DWHOLEWAY -o build/prints-whole tools/prints.m "$PWD/build/soft/soft.dylib" 2>&1 | { grep -v "ld: warning: building for macOS" || true; }
[ -x build/qpu-run ] || bash tools/qpu-run.sh
failed=0
export V3DCACHE="${V3DCACHE:-}" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"; V3DBASE=0x8000000 build/prints "$V3DBUNDLE" build/prints.metallib "$work" || failed=1
for folder in "$work/soft" ""; do
    perl -e 'alarm 100; exec @ARGV' build/prints-whole build/prints.metallib ${folder:+"$folder"} 2> "$work/said.txt" || { failed=1; tail -5 "$work/said.txt"; }
done
exit $failed
