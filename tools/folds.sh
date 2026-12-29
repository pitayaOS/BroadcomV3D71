#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# folds.sh [<part>]: what needs SIMD groups of 32 threads, the whole way with the software GPU: tools/folds.m says what. Nothing runs on this Mac's GPU.
# Parts: copies statistics products attention guarded taken. V3DBUNDLE: another plug-in than the one that is built. Needs tools/build-plugin.sh and tools/soft/build.sh
set -euo pipefail; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/folds.XXXXXX")"
trap 'rm -rf "$work"' EXIT
[ -f build/soft/soft.dylib ] || bash tools/soft/build.sh
xcrun metal -std=metal3.2 -mmacosx-version-min=26.0 -S -emit-llvm -o "$work/folds.ll" tools/folds.metal
sed -E 's/@copy_in\(/@air.simdgroup_async_copy_2d.p3i8.p1i8(/; s/@copy_out\(/@air.simdgroup_async_copy_2d.p1i8.p3i8(/; s/@wait_for\(/@air.wait_simdgroup_events(/; s/@yield_for\(/@llvm.agx3.yield(/' \
    "$work/folds.ll" > "$work/named.ll"
xcrun metal -mmacosx-version-min=26.0 -o build/folds.metallib "$work/named.ll"
xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -O1 -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -framework Foundation -framework Metal \
    -framework MetalPerformanceShaders -framework MetalPerformanceShadersGraph -o build/folds tools/folds.m "$PWD/build/soft/soft.dylib" 2>&1 | { grep -v "ld: warning: building for macOS" || true; }
export V3DCACHE="${V3DCACHE:-}" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"
status=0
for part in ${1:-copies statistics products attention guarded taken}; do
    perl -e 'alarm 100; exec @ARGV' build/folds build/folds.metallib "$part" 2> "$work/said.txt" || { status=1; echo "folds: $part: FAILED"; }
    { grep -E "left out|refused|no program|error|qpu-run:" "$work/said.txt" || true; } | sort | uniq -c | sort -rn | head -5 | cut -c1-300
done
exit $status
