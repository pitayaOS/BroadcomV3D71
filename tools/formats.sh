#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# formats.sh [<part of a name>...]: each of Metal's pixel formats written, read, drawn, blended, resolved and copied by functions and passes: our plug-in with the V3D in software behind it
# (tools/soft), against this Mac's GPU. tools/soft/formats.m says what each name means. Under a minute. V3DBUNDLE=<another plug-in>.
set -euo pipefail; cd "$(dirname "$0")/.."
out="$PWD/build/soft"; bundle="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"; mkdir -p "$out"
[ -e "$bundle/Contents/MacOS/BroadcomV3D71MTLDriver" ] || { echo "formats.sh: no plug-in at $bundle: tools/build-plugin.sh makes it" >&2; exit 2; }
new=no; for file in tools/soft/soft.m tools/soft/softgpu.c tools/soft/blocks.[ch] tools/qpu-run.c tools/soft/softgpu.h tools/soft/build.sh tools/programs/pretend.m BroadcomV3D71MTLDriver/BroadcomV3D71Tiling.[mh]; do [ "$out/nets" -nt "$file" ] || new=yes; done
[ $new = no ] || bash tools/soft/build.sh
[ "$out/formats" -nt tools/soft/formats.m ] && [ "$out/formats" -nt "$out/soft.dylib" ] || { rm -f "$out/formats.numbers"
    xcrun clang -O1 -g -fobjc-arc -Wall -Wextra -Wno-unused-parameter -framework Foundation -framework Metal -framework IOSurface tools/soft/formats.m "$out/soft.dylib" -o "$out/formats"; }
[ -e "$out/formats.numbers" ] || V3DREAL=1 "$out/formats" "$out/formats.numbers" || { rm -f "$out/formats.numbers"; exit 1; }
code=0; V3DLOG=1 V3DCACHE="${V3DCACHE:-}" V3DSOFTCUT="${V3DSOFTCUT:-1}" V3DSTALE="${V3DSTALE:-5a}" V3DBUNDLE="$bundle" "$out/formats" "$out/formats.numbers" "$@" 2> "$out/formats.log" | tee "$out/formats.txt" | grep -E "FAILED|formats: [0-9]+ as" || code=$?
grep -q " refused, on .* V3D" "$out/formats.txt" || { echo "formats.sh: FAILED: it did not end, or not on our device"; tail -3 "$out/formats.log"; exit 1; }
! grep -q "FAILED" "$out/formats.txt"
