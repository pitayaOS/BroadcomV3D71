#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# halvesonpi.sh build | <soft.dylib>: builds tools/halvesonpi.m, whose head says what it asks a V3D: build/pi/halvesonpi, to be copied to a Pi and run there without arguments (a minute or two beside the desktop; the
# line RIGHT or WRONG, and a table behind it), and build/halvesonpi for a Mac. Each is one file with its functions in it. The Pi's has no signed pointers (tools/plainreturns.py): a Mac cannot run it.
# With the V3D in software: tries it there, which says nothing of the time; and then with mistakes in the plug-in, each of which it has to find. PLANTED=no: without these.
# (With V3DCOPIED=2 the driver leaves out the copy for sampling from the first command buffer on, and notes which tiles of it are old. A pass that stores the copy along is right whatever is noted, so that a
# mistake in the note shows only this way.)
#
set -euo pipefail; cd "$(dirname "$0")/.."; [ $# = 1 ] || { sed -n '6,9p' "$0"; exit 2; }
mkdir -p build/pi
metal="$(ls -d /private/var/run/com.apple.security.cryptexd/mnt/com.apple.MobileAsset.MetalToolchain-*/Metal.xctoolchain/usr/bin/metal 2>/dev/null | tail -1 || true)" # (as in build-plugin.sh)
if [ -n "$metal" ]; then "$metal" -w -mmacosx-version-min=26.0 -o build/halvesonpi.metallib tools/halvesonpi.metal
else xcrun metal -w -mmacosx-version-min=26.0 -o build/halvesonpi.metallib tools/halvesonpi.metal; fi
xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -arch arm64e -O2 -fobjc-arc -fmodules -Wall -Wextra -Werror -Wno-unused-parameter -Wimplicit-retain-self -Icompiler \
    -framework Foundation -framework Metal -framework CoreGraphics -framework IOKit -framework IOSurface -Wl,-sectcreate,__TEXT,__metallib,build/halvesonpi.metallib -o build/halvesonpi tools/halvesonpi.m
codesign --force --sign - build/halvesonpi 2> /dev/null # (it says that it replaces the linker's signature)
cp build/halvesonpi build/pi/halvesonpi; /usr/bin/python3 -I tools/plainreturns.py --pi build/pi/halvesonpi
codesign --force --sign - build/pi/halvesonpi 2> /dev/null
[ "$1" != build ] || exit 0
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; bundle="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"; work=build/halves.d; rm -rf "$work"; mkdir -p "$work/objects"
lipo build/halvesonpi -thin arm64 -output "$work/halvesonpi" # (a Mac may take the other half, for which there is no V3D in software)
try() { env V3DSOFTSKIPS=1 V3DLOG=0 V3DPATCH=10 V3DBUNDLE="$1" "${@:3}" DYLD_INSERT_LIBRARIES="$soft" "$work/halvesonpi" few > "$2" 2>&1 || true; } # <bundle> <what it says> [<name>=<value>]...
for copied in "" V3DCOPIED=2; do
    try "$bundle" "$work/said.txt" ${copied:+"$copied"}; echo "${copied:-as it is}:"; grep -v BroadcomV3D71Device "$work/said.txt"
    grep -q '^RIGHT' "$work/said.txt" || { echo "halvesonpi: FAILED"; exit 1; }
done
[ "${PLANTED:-yes}" != no ] || { echo "halvesonpi: ok, without the mistakes"; exit 0; }
flags=(-isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O1 -w -fobjc-arc -fmodules -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -IBroadcomV3D71MTLDriver/mesa -Icompiler)
for f in BroadcomV3D71MTLDriver/*.[mc]; do printf '%s\0' "$f"; done | xargs -0 -P 4 -I{} sh -c 'f="$1"; shift; exec xcrun clang "$@" -c "$f" -o "$0/$(basename "$f").o"' "$work/objects" {} "${flags[@]}"
n=0
plant() { # <what> <what is there> <and with the mistake>, in BroadcomV3D71RenderPass.m
    n=$((n + 1)); local folder="$work/planted$n"; mkdir -p "$folder"; cp -R "$bundle" "$folder/it.bundle"
    /usr/bin/python3 -I - "$folder/BroadcomV3D71RenderPass.m" "$2" "$3" <<'END' || { echo "halvesonpi: FAILED: cannot be planted: $1"; exit 1; }
import sys
text = open("BroadcomV3D71MTLDriver/BroadcomV3D71RenderPass.m").read()
if text.count(sys.argv[2]) != 1: sys.exit(f"halvesonpi.sh: {sys.argv[2]!r} is there {text.count(sys.argv[2])} times")
open(sys.argv[1], "w").write(text.replace(sys.argv[2], sys.argv[3]))
END
    xcrun clang "${flags[@]}" -c "$folder/BroadcomV3D71RenderPass.m" -o "$folder/one.o"
    xcrun clang "${flags[@]}" -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface -o "$folder/it.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$folder/one.o" $(ls "$work"/objects/*.o | grep -v 'BroadcomV3D71RenderPass\.m\.o')
    codesign --force --sign - "$folder/it.bundle" 2> /dev/null; try "$PWD/$folder/it.bundle" "$folder/said.txt" V3DCOPIED=2
    grep -q '^WRONG' "$folder/said.txt" && echo "planted: $1: found: $(grep -m1 '^WRONG' "$folder/said.txt" | cut -c1-150)" || { echo "halvesonpi: FAILED: not found: $1"; tail -4 "$folder/said.txt"; exit 1; }
    rm -rf "$folder"
}
plant "a tile is not halved" "&halved.tileHeight : &halved.tileWidth) /= 2;" "&halved.tileHeight : &halved.tileWidth) /= 1;"
plant "the last row of tiles is forgotten" "down = (height + tileHeight - 1) / tileHeight;" "down = pass->halves ? MAX(height / tileHeight, 1u) : (height + tileHeight - 1) / tileHeight;"
plant "what was drawn is still counted in whole tiles" "    _pass.tileHeight = _inFrame.tileHeight;
" ""
echo "halvesonpi: ok, $n mistakes found"
