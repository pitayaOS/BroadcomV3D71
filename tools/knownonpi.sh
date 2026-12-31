#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# knownonpi.sh build | <soft.dylib>: builds tools/knownonpi.m, whose head says what it asks a V3D: build/pi/knownonpi, to be copied to a Pi and run there without arguments (a minute or two beside the desktop; its last
# line is RIGHT or WRONG), and build/knownonpi for a Mac. Each is one file with its functions in it. The Pi's has no signed pointers, which its processor has not (tools/plainreturns.py): a Mac cannot run it.
# With the V3D in software: tries it there; and once more with a V3D that rounds otherwise for one of its three runs (PLANT=<1 to 3>), which it has to find.
#
set -euo pipefail; cd "$(dirname "$0")/.."; [ $# = 1 ] || { sed -n '6,8p' "$0"; exit 2; }
mkdir -p build/pi
metal="$(ls -d /private/var/run/com.apple.security.cryptexd/mnt/com.apple.MobileAsset.MetalToolchain-*/Metal.xctoolchain/usr/bin/metal 2>/dev/null | tail -1 || true)" # (as in build-plugin.sh)
if [ -n "$metal" ]; then "$metal" -w -Itools -mmacosx-version-min=26.0 -o build/knownonpi.metallib tools/knownonpi.metal
else xcrun metal -w -Itools -mmacosx-version-min=26.0 -o build/knownonpi.metallib tools/knownonpi.metal; fi
xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -arch arm64e -O2 -fobjc-arc -fmodules -Wall -Wextra -Werror -Wno-unused-parameter -Wimplicit-retain-self -Icompiler \
    -framework Foundation -framework Metal -framework CoreGraphics -framework IOKit -framework IOSurface -Wl,-sectcreate,__TEXT,__metallib,build/knownonpi.metallib -o build/knownonpi tools/knownonpi.m
codesign --force --sign - build/knownonpi 2> /dev/null # (it says that it replaces the linker's signature)
cp build/knownonpi build/pi/knownonpi; /usr/bin/python3 -I tools/plainreturns.py --pi build/pi/knownonpi
codesign --force --sign - build/pi/knownonpi 2> /dev/null
[ "$1" != build ] || exit 0
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; export V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" V3DLOG=0 V3DPATCH="${V3DPATCH:-10}"
lipo build/knownonpi -thin arm64 -output build/knownonpi-arm64 # (a Mac may take the other half, for which there is no V3D in software)
DYLD_INSERT_LIBRARIES="$soft" build/knownonpi-arm64 few > build/knownonpi.txt 2>&1 || true
cat build/knownonpi.txt; tail -1 build/knownonpi.txt | grep -q '^RIGHT' || { echo "knownonpi: FAILED"; exit 1; }
[ "$(awk '/^counts: [0-9]* windows/ && /painted: 0; more though nothing is: 0$/ && $4 > 20 && $2 - $4 > 10' build/knownonpi.txt | wc -l | tr -d ' ')" = 3 ] || { echo "knownonpi: FAILED: the counts of the V3D in software are not the painted pixels"; exit 1; }
grep -q 'pipelines that end early [1-9]' build/knownonpi.txt || { echo "knownonpi: FAILED: no pipeline ends early"; exit 1; }
grep -q '[1-9][0-9]* with one$' build/knownonpi.txt || { echo "knownonpi: FAILED: no draw had a program for known numbers"; exit 1; }
for run in 2 3; do
    PLANT=$run DYLD_INSERT_LIBRARIES="$soft" build/knownonpi-arm64 few > "build/knownonpi-$run.txt" 2>&1 || true
    tail -1 "build/knownonpi-$run.txt" | grep -q '^WRONG' && grep -q 'pictures, [1-9][0-9]* are others' "build/knownonpi-$run.txt" || { echo "knownonpi: FAILED: another rounding in run $run is not found"; exit 1; }
done
echo "knownonpi: ok"
