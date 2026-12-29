#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# regions.sh <soft.dylib> [<passes, 150 if not said>] [<seed>]: whether a draw reads none but the pixels of its textures that the plug-in says it may read (BroadcomV3D71LookingDraw.h). tools/regions.m draws by
# chance, 64 draws a pass; the V3D in software (tools/soft/build.sh makes it) notes each pixel that its texture unit fetches, and tools/regions.py compares. All of it once more with programs that were
# kept, and what Core Animation draws; and with functions that chance made, and pictures that are read in other ways (tools/unread.m). Then the plug-in is broken on purpose in some ways, each of which has to be found. V3DBUNDLE=<another plug-in>. PLANTED=no: without the last.
set -euo pipefail; cd "$(dirname "$0")/.."
[ $# -ge 1 ] || { sed -n '5,8p' "$0"; exit 2; }
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; passes="${2:-150}"; seed="${3:-1}"
work="$(mktemp -d "${TMPDIR:-/tmp}/regions.XXXXXX")"; trap 'rm -rf "$work"' EXIT
export V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"; failed=0
xcrun metal -mmacosx-version-min=26.0 -o "$work/regions.metallib" tools/regions.metal
python3 -I tools/regions-functions.py "$seed" 200 > "$work/any.metal"; xcrun metal -mmacosx-version-min=26.0 -w -o "$work/any.metallib" "$work/any.metal"
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal -framework IOSurface tools/regions.m "$soft" -o "$work/regions" 2> "$work/built.txt" \
    || { cat "$work/built.txt"; exit 1; }
try() { # <name> <kept programs, or nothing> <arguments of regions>...
    local name="$1" kept="$2"; shift 2; : > "$work/$name.txt"
    V3DCACHE="$kept" V3DREADS="$work/$name.txt" perl -e 'alarm 400; exec @ARGV' "$work/regions" "${library:-$work/regions.metallib}" "$@" > "$work/$name.log" 2>&1
}
try cases "" cases && python3 -I tools/regions.py "$work/cases.txt" -n || { tail -2 "$work/cases.log"; echo "regions: FAILED: cases"; failed=1; }
# Functions that were made by chance (tools/regions-functions.py), and pictures that are read in other ways than by the texture unit, or by nobody that was noted (tools/unread.m)
library="$work/any.metallib" try any "" "$seed" "$passes" && python3 -I tools/regions.py "$work/any.txt" || { tail -2 "$work/any.log"; echo "regions: FAILED: functions made by chance"; failed=1; }
xcrun metal -mmacosx-version-min=26.0 -o "$work/unread.metallib" tools/unread.metal
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal -framework IOSurface tools/unread.m "$soft" -o "$work/unread" 2> "$work/built.txt" \
    || { cat "$work/built.txt"; exit 1; }
V3DCACHE="" perl -e 'alarm 400; exec @ARGV' "$work/unread" "$work/unread.metallib" 2> "$work/unread.log" || { tail -2 "$work/unread.log"; echo "regions: FAILED: pictures that are read in other ways"; failed=1; }
mkdir "$work/kept"
for kept in "" "$work/kept" "$work/kept"; do
    try chance "$kept" "$seed" "$passes" && python3 -I tools/regions.py "$work/chance.txt" -n || { tail -2 "$work/chance.log"; echo "regions: FAILED: by chance"; failed=1; }
done
# What Core Animation draws for a desktop (tools/desk.m), and how much of what its functions read is known: said, and no more asked than that it is right
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -IBroadcomV3D71 -framework Foundation -framework QuartzCore -framework CoreVideo -framework IOSurface -framework Metal tools/desk.m "$soft" \
    -o "$work/desk" 2> "$work/built.txt" || { cat "$work/built.txt"; exit 1; }
V3DCACHE="$work/kept" V3DREADS="$work/desk.txt" DESKWIDTH=960 DESKHEIGHT=540 perl -e 'alarm 400; exec @ARGV' "$work/desk" "$V3DBUNDLE" "$work/pictures" filmwindow scroll move login > "$work/desk.log" 2>&1 \
    && python3 -I tools/regions.py "$work/desk.txt" -f || { tail -2 "$work/desk.log"; echo "regions: FAILED: Core Animation"; failed=1; }
# (switched off, nobody knows anything)
V3DREGIONS=0 try off "" cases || failed=1
if grep "^draw" "$work/off.txt" | grep -v " unknown switched off" > /dev/null; then echo "regions: FAILED: V3DREGIONS=0"; failed=1; fi

# <name>@<file>@<what is there>@<and with the mistake>, and @<case> where a case of tools/unread.m has to find it, or @any: the functions made by chance
planted=(
    'an offset in pixels@BroadcomV3D71Regions.c@beside) + by.low, high = floor(place.high + beside) + by.high@beside) + 0 * by.low, high = floor(place.high + beside) + 0 * by.high'
    'the pixels beside it that a filter takes@BroadcomV3D71Regions.c@counts ? 0 : 0.5 + 0.125@counts ? 0 : 0'
    'an offset out of a buffer@BroadcomV3D71Regions.c@around(a.low + b.low, a.high + b.high@around(a.low, a.high'
    'a sampler that begins again@BroadcomV3D71Regions.c@(wrap == 1 || wrap == 3)@(wrap != 2)'
    'a sampler that turns round@BroadcomV3D71Regions.c@!counts && wrap == 0 &&@!counts &&'
    'the other instances@BroadcomV3D71Regions.c@i < triangles * draw->instances@i < triangles'
    'the other of two ways@BroadcomV3D71Regions.c@V3DC_STEP_EITHER: return between(fmin(a.low, b.low), fmax(a.high, b.high))@V3DC_STEP_EITHER: return a'
    'that a triangle is seen from its side@BroadcomV3D71Regions.c@const bool straight = @const bool straight = true || '
    'another texture over the memory@BroadcomV3D71LookingDraw.m@    if (!BroadcomV3D71Overlap(a, b) && @    if (a != b || '
    'the first vertex that indices count from@BroadcomV3D71Covered.c@return 0; // a strip begins again there@return 0; } else { vertex -= (uint32_t)draw->baseVertex;'
    'the smallest and greatest product@BroadcomV3D71Regions.c@fmin(fmin(p[0], p[1]), fmin(p[2], p[3])), fmax(fmax(p[0], p[1]), fmax(p[2], p[3])), 0, share);@fmin(p[0], p[3]), fmax(p[0], p[3]), 0, share);@any'
    'which slice a view begins with@BroadcomV3D71LookingDraw.m@*slice += texture.parentRelativeSlice;@@view-of-a-view'
    'that memory is read as a buffer@BroadcomV3D71LookingDraw.m@if (spansMeet(&read, &one))@if (false)@buffer-and-texture'
    'that vertices read a texture@BroadcomV3D71LookingDraw.m@for (id<MTLTexture> other in draw->_others)@for (id<MTLTexture> other in (NSArray *)nil)@vertex-texture'
    'that programs may be others when the job runs@BroadcomV3D71LookingDraw.m@draw->_keyed != nil && @false && @named-late'
    'the last pixels of a tile@BroadcomV3D71LookingDraw.m@(boxes[i].right + width - 1) / width@boxes[i].right / width@tiles'
    'what draws and is no draw@BroadcomV3D71RenderPass.m@_lists == nil && _lookedAt != 0 && _lookedAt == _drawsPut;@YES;@list-of-commands'
)
plant() { # <number>
    local name file from to only folder="$work/planted$1"; IFS=@ read -r name file from to only <<< "${planted[$1]}"
    mkdir -p "$folder"; cp -R BroadcomV3D71MTLDriver "$folder/source"; cp -R "$V3DBUNDLE" "$folder/it.bundle"
    python3 -I - "$folder/source/$file" "$from" "$to" <<'END' || return 3
import sys
path, old, new = sys.argv[1:]; text = open(path).read()
if text.count(old) != 1: sys.exit(f"regions.sh: {old!r} is there {text.count(old)} times")
open(path, "w").write(text.replace(old, new))
END
    xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O1 -w -fobjc-arc -fmodules -bundle -framework Foundation -framework Metal -framework IOKit \
        -framework IOSurface -IBroadcomV3D71 -I"$folder/source" -I"$folder/source/mesa" -Icompiler -o "$folder/it.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$folder"/source/*.m "$folder"/source/*.c || return 3
    codesign --force --sign - "$folder/it.bundle" 2> /dev/null
    if [ -n "$only" ] && [ "$only" != any ]; then
        V3DCACHE="" V3DBUNDLE="$folder/it.bundle" "$work/unread" "$work/unread.metallib" "$only" > "$folder/said.txt" 2> /dev/null && return 1
        grep -q "WRONG PIXELS" "$folder/said.txt"; return
    fi
    library="$work/${only:-regions}.metallib" V3DBUNDLE="$folder/it.bundle" try "planted$1" "" "$seed" 60 || true
    python3 -I tools/regions.py "$work/planted$1.txt" > "$folder/said.txt" && return 1
    grep -q "^WRONG: draw .* outside of" "$folder/said.txt" || return 1
}
if [ "${PLANTED:-yes}" != no ]; then
    for ((k = 0; k < ${#planted[@]}; k += 3)); do
        running=()
        for ((n = k; n < k + 3 && n < ${#planted[@]}; n++)); do plant "$n" & running+=("$!"); done
        n=$k
        for one in "${running[@]}"; do
            if wait "$one"; then echo "forgotten: ${planted[$n]%%@*}: found"; else echo "forgotten: ${planted[$n]%%@*}: NOT FOUND, or not planted"; failed=1; fi
            n=$((n + 1))
        done
    done
fi
[ $failed = 0 ] && echo "regions: ok" || { echo "regions: FAILED"; exit 1; }
