#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# gles.sh [<drawing>...]: Apple's OpenGL ES (that of iPhone and iPad programs on a Mac) on the driver's device that pretends, without a Pi: the drawings of
# tools/gles/drawings.m, each in a program of its own. A drawing holds if OpenGL ES finds no error and the driver leaves nothing out; whether a picture is
# right only a Pi or tools/qpu-run can say. The program is a Catalyst one. Apple's SDK has no OpenGL ES for those, but every Mac has the framework: the headers
# are the iPhone SDK's, and the list of its functions is that SDK's with another name of the platform. Both are read here and not kept in git.
set -euo pipefail; cd "$(dirname "$0")/.."; out=build/gles; rm -rf "${out:?}"; mkdir -p "$out/ours" "$out/frameworks/OpenGLES.framework"
mac=$(xcrun --sdk macosx --show-sdk-path); phone=$(xcrun --sdk iphoneos --show-sdk-path)/System/Library/Frameworks/OpenGLES.framework
ln -s "$phone/Headers" "$out/frameworks/OpenGLES.framework/Headers"
sed -E 's/arm64e?-ios( |,|\])/arm64-maccatalyst\1/g; s/arm64-maccatalyst, arm64-maccatalyst/arm64-maccatalyst/g' "$phone/OpenGLES.tbd" > "$out/frameworks/OpenGLES.framework/OpenGLES.tbd"
flags=(-Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations -fobjc-arc)
xcrun clang "${flags[@]}" -target arm64-apple-ios17.0-macabi -isysroot "$mac" -iframework "$mac/System/iOSSupport/System/Library/Frameworks" -F "$out/frameworks" \
    -framework Foundation -framework Metal -framework QuartzCore -framework OpenGLES -o "$out/drawings" tools/gles/drawings.m
xcrun clang "${flags[@]}" -dynamiclib -framework Foundation -framework Metal -framework IOKit -framework CoreGraphics -IBroadcomV3D71 -o "$out/pretend.dylib" tools/opencl/pretend.m
drawings=("$@"); if [ ${#drawings[@]} = 0 ]; then while read -r d; do drawings+=("$d"); done < <(LIST=1 "$out/drawings"); fi
# whether a job stores the first colour from below: the packet 29 with "Flip Y" (bit 7 of its first byte) and the picture's 64 lines, in a surface (raster: format 0)
turned() { python3 -B - "$1"/job-*.txt <<'END'
import re, sys
data = b"".join(bytes.fromhex(line.split()[1]) for path in sys.argv[1:] for line in open(path) if line[0] == "@" and len(line.split()) == 2)
sys.exit(not re.search(rb"\x1d\x80.{5}\x40\x00", data, re.S))
END
}
one() {
    local d="$1" code=0; mkdir -p "$out/ours/$d"
    V3DLOG=1 V3DCACHE="${V3DCACHE:-}" V3DBASE=0x1000 V3DLISTS="$PWD/$out/ours/$d" V3DBUNDLE="$PWD/build/BroadcomV3D71MTLDriver.bundle" PUTIN="$PWD/$out/pretend.dylib" \
        perl -e '$ENV{DYLD_INSERT_LIBRARIES} = $ENV{PUTIN}; alarm 60; exec @ARGV' "$out/drawings" "$out/ours" "$d" > "$out/ours/$d.txt" 2> "$out/ours/$d.err" || code=$?
    if [ $code != 0 ]; then echo "$d: FAILED: exit $code: $(tail -1 "$out/ours/$d.txt" | cut -c1-200)"
    elif grep -E "left out|no program|no texture of format|not written|nothing is drawn with" "$out/ours/$d.err" > "$out/ours/$d.lacks"; then echo "$d: FAILED: $(head -1 "$out/ours/$d.lacks")"
    elif [ -z "$(ls "$out/ours/$d")" ]; then echo "$d: FAILED: no job was made"
    elif ! grep -qs "^draw " "$out/ours/$d"/job-*.txt; then echo "$d: FAILED: its jobs draw nothing but the clear colour, and nobody said why"
    elif [ "$d" = layer ] && ! turned "$out/ours/$d"; then echo "$d: FAILED: its picture is not stored from below, so the window is upside down"
    elif [ "$d" = triangle ] && turned "$out/ours/$d"; then echo "$d: FAILED: a picture that is no window's is stored from below"
    else echo "$d: holds"; fi > "$out/ours/$d.said"
}
n=0; for d in "${drawings[@]}"; do one "$d" & n=$((n + 1)); [ $((n % 2)) != 0 ] || wait; done; wait
right=0; for d in "${drawings[@]}"; do cat "$out/ours/$d.said"; if grep -q ": holds" "$out/ours/$d.said"; then right=$((right + 1)); fi; done
echo "gles: $right of ${#drawings[@]} drawings hold"; [ "$right" = ${#drawings[@]} ]
