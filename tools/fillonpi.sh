#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# fillonpi.sh <folder>: builds tools/fillonpi.m, whose head says what it does: <folder>/pi/fillonpi, to be copied to a Pi and run there, and <folder>/fillonpi for a Mac, which tools/fillformats.sh tries on the V3D in
# software. Each is one file for arm64e and arm64 with its functions in it. The Pi's has no signed pointers, which its processor has not (tools/plainreturns.py, which also refuses what else that lacks): a Mac cannot
# run it. tools/build-plugin.sh makes both, in build/.
set -euo pipefail; mkdir -p "${1:?a folder}"; to="$(cd "$1" && pwd)"; cd "$(dirname "$0")/.."
metal="$(ls -d /private/var/run/com.apple.security.cryptexd/mnt/com.apple.MobileAsset.MetalToolchain-*/Metal.xctoolchain/usr/bin/metal 2>/dev/null | tail -1 || true)" # (as in build-plugin.sh)
if [ -n "$metal" ]; then "$metal" -mmacosx-version-min=26.0 -o "$to/fillonpi.metallib" tools/fillonpi.metal
else xcrun metal -mmacosx-version-min=26.0 -o "$to/fillonpi.metallib" tools/fillonpi.metal; fi
xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -arch arm64e -O2 -fobjc-arc -fmodules -Wall -Wextra -Werror -Wno-unused-parameter -Wimplicit-retain-self \
    -framework Foundation -framework Metal -framework CoreGraphics -framework IOKit -framework IOSurface -Wl,-sectcreate,__TEXT,__metallib,"$to/fillonpi.metallib" -o "$to/fillonpi" tools/fillonpi.m
codesign --force --sign - "$to/fillonpi" 2> /dev/null # (it says that it replaces the linker's signature)
mkdir -p "$to/pi"; cp "$to/fillonpi" "$to/pi/fillonpi"; /usr/bin/python3 -I tools/plainreturns.py --pi "$to/pi/fillonpi"
codesign --force --sign - "$to/pi/fillonpi" 2> /dev/null
