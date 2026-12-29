#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# opengl.sh [<drawing>...]: Apple's OpenGL on the driver's device that pretends, without a Pi: the drawings of tools/opengl/drawings.c, each in a program of its own.
# A drawing holds if OpenGL finds no error and the driver leaves nothing out. Nothing is drawn, so it does not say whether a picture is right: for that a Pi
# runs build/opengl/pi (made here, with a finder: see tools/opengl/find.m), and tools/opengl/compare.py compares with build/opengl/here, drawn by this Mac's GPU.
set -euo pipefail; cd "$(dirname "$0")/.."; out=build/opengl; rm -rf "${out:?}"; mkdir -p "$out/here" "$out/ours" "$out/pi"
flags=(-Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations -Werror)
xcrun clang "${flags[@]}" -framework OpenGL -o "$out/drawings" tools/opengl/drawings.c
xcrun clang "${flags[@]}" -dynamiclib -fobjc-arc -framework Foundation -framework Metal -framework IOKit -framework CoreGraphics -IBroadcomV3D71 -o "$out/pretend.dylib" tools/opencl/pretend.m
xcrun clang "${flags[@]}" -mmacosx-version-min=26.0 -framework OpenGL -o "$out/pi/drawings" tools/opengl/drawings.c
xcrun clang "${flags[@]}" -mmacosx-version-min=26.0 -framework OpenCL -o "$out/pi/kernels" tools/opencl/kernels.c
xcrun clang "${flags[@]}" -mmacosx-version-min=26.0 -dynamiclib -fobjc-arc -framework Foundation -framework IOKit -o "$out/pi/find.dylib" tools/opengl/find.m
# for a Pi, or macOS in QEMU (without v3dgl=0): the kext's part of a window (as root), and the benchmark, which looks at its own window too
xcrun clang "${flags[@]}" -mmacosx-version-min=26.0 -fobjc-arc -O1 -framework Foundation -framework IOKit -framework IOSurface -framework Metal -IBroadcomV3D71 -o "$out/pi/windows" tools/opengl/windows.m
xcrun clang "${flags[@]}" -mmacosx-version-min=26.0 -fobjc-arc -O2 -framework AppKit -framework OpenGL -framework IOKit -o "$out/pi/bench" tools/opengl/bench.m
drawings=("$@"); if [ ${#drawings[@]} = 0 ]; then while read -r d; do drawings+=("$d"); done < <(LIST=1 "$out/drawings"); fi
"$out/drawings" "$out/here" "${drawings[@]}" > "$out/here.txt" 2> "$out/here.err"
one() {
    local d="$1" code=0; mkdir -p "$out/ours/$d"
    # (perl: a drawing that waits for ever is ended; a system's program would drop the inserted library, so it is named only there)
    V3DLOG=1 V3DCACHE="${V3DCACHE:-}" V3DBASE=0x1000 V3DLISTS="$PWD/$out/ours/$d" V3DBUNDLE="$PWD/build/BroadcomV3D71MTLDriver.bundle" PUTIN="$PWD/$out/pretend.dylib" \
        perl -e '$ENV{DYLD_INSERT_LIBRARIES} = $ENV{PUTIN}; alarm 60; exec @ARGV' "$out/drawings" "$out/ours" "$d" > "$out/ours/$d.txt" 2> "$out/ours/$d.err" || code=$?
    if ! grep -q "renderer Broadcom" "$out/ours/$d.err"; then echo "$d: FAILED: it was not drawn by our device"
    elif [ $code != 0 ]; then echo "$d: FAILED: exit $code: $(tail -1 "$out/ours/$d.txt")"
    elif grep -E "left out|no program|not written|nothing is drawn with" "$out/ours/$d.err" > "$out/ours/$d.lacks"; then echo "$d: FAILED: $(head -1 "$out/ours/$d.lacks")"
    else echo "$d: holds"; fi > "$out/ours/$d.said"
}
n=0; for d in "${drawings[@]}"; do one "$d" & n=$((n + 1)); [ $((n % 8)) != 0 ] || wait; done; wait
right=0; for d in "${drawings[@]}"; do if grep -q ": holds" "$out/ours/$d.said"; then right=$((right + 1)); else cat "$out/ours/$d.said"; fi; done
echo "opengl: $right of ${#drawings[@]} drawings hold"; [ "$right" = ${#drawings[@]} ]
