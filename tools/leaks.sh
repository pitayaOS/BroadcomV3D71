#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# leaks.sh [<another libBroadcomV3D71Compiler.dylib>]: that the compiler leaves no memory behind for the functions of tools/leaks.metal. Needs the built
# plug-in, whose compiler it takes, and no GPU.
set -euo pipefail; cd "$(dirname "$0")/.."
work=build/leaks-work library="${1:-build/BroadcomV3D71MTLDriver.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib}"; rm -rf "$work"; mkdir -p "$work"
cc -O2 -Wall -Icompiler -o build/leaks tools/leaks.c
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/leaks.metallib" tools/leaks.metal
python3 tools/metallib.py "$work/leaks.metallib" "$work" > /dev/null
V3DC_ALONE=1 build/leaks "$library" "$work/corners.bc" "$work/crowded.bc" "$work/roomy.bc" "$work/image.bc"
