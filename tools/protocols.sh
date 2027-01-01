#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# protocols.sh <soft.dylib> [<folder for the lists> [<part of a name>]]: all of Metal's public headers by machine (tools/protocols.m): which methods, values and limits the driver has, beside
# this Mac's GPU, which only makes objects. The lists: ours.txt, this-mac.txt and what tools/protocols.py makes of them, report.txt. REAL=no: without this Mac's GPU. Exit 1 if a call ends the
# program that does not on this Mac's, or if something is there that tools/protocols-known.txt does not name.
set -euo pipefail
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; cd "$(dirname "$0")/.."; root="$PWD"
work="${2:-$(mktemp -d "${TMPDIR:-/tmp}/protocols.XXXXXX")}"; part="${3:-}"; mkdir -p "$work"; work="$(cd "$work" && pwd)"
[ -n "${2:-}" ] || trap 'rm -rf "$work"' EXIT
sdk="$(xcrun --sdk macosx --show-sdk-path)"; headers="$sdk/System/Library/Frameworks/Metal.framework/Headers"
xcrun clang -extract-api -x objective-c-header --product-name=Metal -isysroot "$sdk" -target arm64-apple-macos26.5 -fmodules "$headers"/*.h -o "$work/api.json"
python3 -I tools/protocols.py list "$work/api.json" "$headers" "$work/protocols.inc"
xcrun -sdk macosx metal -mmacosx-version-min=26.0 -o "$work/protocols.metallib" tools/protocols.metal
xcrun clang -O1 -g -fobjc-arc -fmodules -Wall -Wno-unused-function -arch arm64 -mmacosx-version-min=26.0 -I"$work" -framework Foundation -framework Metal -framework IOSurface -framework QuartzCore -o "$work/protocols" tools/protocols.m
run() { # <name> <setting>...
    local name="$1"; shift; mkdir -p "$work/tmp-$name"
    env "$@" TMPDIR="$work/tmp-$name/" PROTOCOLSLOG="$work/$name.log" V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/protocols" "$work/protocols.metallib" $part > "$work/$name.txt"
}
run ours V3DNUMBER=1 & # (the number of this Mac's own GPU, by which Metal looks for the device of a shared texture)
ours=$!
if [ "${REAL:-yes}" = yes ]; then run this-mac V3DREAL=1; else : > "$work/this-mac.txt"; fi
wait $ours
python3 -I tools/protocols.py report "$work/ours.txt" "$work/this-mac.txt" tools/protocols-known.txt > "$work/report.txt" && code=0 || code=$?
tail -1 "$work/report.txt"; exit $code
