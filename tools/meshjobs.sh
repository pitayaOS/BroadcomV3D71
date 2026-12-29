#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# meshjobs.sh: mesh functions without a GPU (tools/meshjobs.c says what). Needs build/BroadcomV3D71MTLDriver.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib and build/qpu-run
set -euo pipefail; cd "$(dirname "$0")/.."
work=build/meshjobs/run; mkdir -p "$work"
[ -x build/qpu-run ] || bash tools/qpu-run.sh
xcrun -sdk macosx metal -std=metal3.2 -mmacosx-version-min=26.0 -o "$work/meshjobs.metallib" tools/meshjobs.metal
python3 tools/metallib.py "$work/meshjobs.metallib" "$work"
rm -f build/meshjobs/meshjobs; xcrun clang -O1 -g -Wall -Wextra -Werror -mmacosx-version-min=26.0 tools/meshjobs.c -o build/meshjobs/meshjobs
build/meshjobs/meshjobs "$work"
