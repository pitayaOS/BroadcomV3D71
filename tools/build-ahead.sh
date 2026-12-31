#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# build-ahead.sh: build/pi/BroadcomV3D71Ahead, the program that compiles ahead what macOS's setup has no time to wait for (BroadcomV3D71Ahead.m), and beside it the file for launchd
# build-ahead.sh test: whether it asks for what the setup asks for, on the V3D in software (tools/soft/build.sh), with this Mac's own library; and that a new user compiles nothing after it
set -euo pipefail; cd "$(dirname "$0")/.."; out=build/pi/BroadcomV3D71Ahead; mkdir -p build/pi
xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O2 -fobjc-arc -fmodules -Wall -Wextra -Werror -framework Foundation -framework Metal -o "$out" BroadcomV3D71Ahead/BroadcomV3D71Ahead.m
codesign -f -s - -i io.xcr.BroadcomV3D71Ahead "$out" 2> /dev/null; cp BroadcomV3D71Ahead/io.xcr.BroadcomV3D71Ahead.plist build/pi/; plutil -lint -s build/pi/io.xcr.BroadcomV3D71Ahead.plist
[ "${1:-}" = test ] || exit 0
[ -f build/soft/soft.dylib ] || { echo "ahead: FAILED: no V3D in software: tools/soft/build.sh"; exit 1; }
work="$(mktemp -d "${TMPDIR:-/tmp}/ahead.XXXXXX")"; trap 'rm -rf "$work"' EXIT; mkdir -m 755 "$work/library"; mkdir "$work/root" "$work/new"
# As launchd starts it, nobody waits for the plug-in's files but the program itself (V3DENDS=now), and the disk is busy (V3DWRITESLATE)
run() { env V3DLOG=1 V3DENDS=now V3DWRITESLATE=200 V3DBUNDLE="$PWD/build/BroadcomV3D71MTLDriver.bundle" V3DCACHE="$work/$1" V3DSHARED="$work/library/ours:$(id -u)" \
    perl -e '$ENV{DYLD_INSERT_LIBRARIES} = shift; alarm 100; exec @ARGV' "$PWD/build/soft/soft.dylib" "$PWD/$out" 2>&1; }
first="$(run root)" || { echo "ahead: FAILED: $(tail -2 <<< "$first")"; exit 1; }
if grep -q "does not have the text" <<< "$first"; then echo "ahead: this Mac's macOS does not have the text: nothing to compare"; exit 0; fi
# How many instructions the two programs have was seen in Setup Assistant's own log, on a Pi with macOS 27.3.1
got="$(grep -oE "for contents [12]: [0-9]+ instructions" <<< "$first" | grep -oE "[0-9]+ instructions" | tr '\n' ' ')"
if [ "$got" = "11912 instructions 11913 instructions " ]; then echo "ahead: it compiles the two programs that Setup Assistant asks for"
else echo "ahead: it compiles $got(with macOS 27.3.1's text and this compiler they were 11912 and 11913)"; fi
second="$(run new)"; [ "$(grep -c "are not kept yet\|took [0-9]* ms to find" <<< "$second" || true)" = 0 ] && grep -q "all is compiled" <<< "$second" || { echo "ahead: FAILED: a new user compiles: $(grep "not kept yet" <<< "$second")"; exit 1; }
echo "ahead: and a new user compiles nothing"
# The program without its wait has to be noticed, or the test above says nothing of it
sed 's/^                written();$//' BroadcomV3D71Ahead/BroadcomV3D71Ahead.m > "$work/hasty.m"; ! cmp -s "$work/hasty.m" BroadcomV3D71Ahead/BroadcomV3D71Ahead.m || { echo "ahead: FAILED: the mistake is not in it"; exit 1; }
xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O2 -fobjc-arc -fmodules -w -framework Foundation -framework Metal -o "$work/hasty" "$work/hasty.m"
files="$(find "$work/library/ours" -type f | wc -l | tr -d ' ')"; rm -rf "$work/library/ours" "$work/root"; mkdir "$work/root"; out="$work/hasty"; case "$out" in /*) ;; *) out="$PWD/$out";; esac
env V3DENDS=now V3DWRITESLATE=200 V3DBUNDLE="$PWD/build/BroadcomV3D71MTLDriver.bundle" V3DCACHE="$work/root" V3DSHARED="$work/library/ours:$(id -u)" perl -e '$ENV{DYLD_INSERT_LIBRARIES} = shift; alarm 100; exec @ARGV' "$PWD/build/soft/soft.dylib" "$out" > /dev/null 2>&1 || true
left="$(find "$work/library/ours" -type f ! -name '*.new' 2>/dev/null | wc -l | tr -d ' ')"
[ "$left" -lt "$files" ] && echo "ahead: without its wait it leaves $left of $files files" || { echo "ahead: FAILED: without its wait it leaves all files, too: this test does not see whether it waits"; exit 1; }
