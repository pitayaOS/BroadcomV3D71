#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# past.sh [<soft.dylib>]: tools/past.m with the plug-in in build/ and the GPU in software (tools/soft/build.sh makes it): as it comes; with all the CPU's copies by the rows
# (V3DSTRAIGHT=0); and past them wherever it can be (2), with the rows as they are and full of 0xee until somebody asks for them. The last line is "past: ok", or what failed.
set -u; cd "$(dirname "$0")/.." || exit 1
soft="${1:-build/soft/soft.dylib}"; case "$soft" in /*) ;; *) soft="$PWD/$soft";; esac
out="$(mktemp -d "${TMPDIR:-/tmp}/past.XXXXXX")" || exit 1
trap 'rm -rf "$out"' EXIT
xcrun metal -mmacosx-version-min=26.0 -o "$out/past.metallib" tools/past.metal || exit 1
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Metal -framework Foundation -o "$out/past" tools/past.m || exit 1
bad=0; cores=0
one() { # V3DSTRAIGHT, V3DROWS, V3DCACHED; 1, 2 or as many cores as there are, by the way's place in the list
    cores=$(((cores + 1) % 3)); V3DCORES=$cores V3DSTRAIGHT="$1" V3DROWS="$2" V3DCACHED="$3" V3DPERF=1 V3DPERFEACH=1 V3DCACHE= V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$out/past" 12 > "$out/$1$2$3.txt" 2> "$out/$1$2$3.err"
}
# The last figure: the copies are memory that the CPU does not cache (0), or does (1); 2: the CPU has other memory for them than the GPU, and only the calls that sync the caches
# copy between the two; 3: so, and half of those calls do nothing, which has to be seen
one 0 1 1 & one 1 1 0 & one 1 1 1 & one 1 1 2 & wait
one 2 1 0 & one 2 1 2 & one 2 2 2 & one 2 1 3 & wait
for way in 011 110 111 112 210 212 222 213; do
    past="$(grep -c "past the rows" "$out/$way.err")"
    echo "V3DSTRAIGHT=${way:0:1} V3DROWS=${way:1:1} V3DCACHED=${way:2:1}: $(tail -1 "$out/$way.txt"), $past copies past the rows"
    if [ "$way" = 213 ]; then
        grep -q FAILED: "$out/$way.txt" || { echo "a missing sync is not seen"; bad=1; }
        continue
    fi
    grep -m 5 FAILED: "$out/$way.txt"
    grep -q "^on Broadcom" "$out/$way.txt" && [ "$(tail -1 "$out/$way.txt")" = "past: ok" ] || bad=1
    if [ "$way" = 011 ]; then [ "$past" = 0 ] || bad=1; else [ "$past" -gt 0 ] || bad=1; fi
done
[ $bad = 0 ] && echo "past: ok" || { echo "past: FAILED ($out)"; exit 1; }
