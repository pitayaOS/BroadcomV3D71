#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# holds.sh <soft.dylib>: what a told picture says of what a texture holds (BroadcomV3D71Told.h, "holds="), bit for bit against what was put into it, by the plug-in on the V3D in software (tools/holds.m, tools/holds.py):
# as it comes; with pictures' copies past their rows, and rows full of nonsense while they are owed (it is the copy that is to be told); and with the processor's caches apart from what the GPU reads and writes.
# A texture whose copy is older than it is (only then rows and copy are not the same when a picture is told). And a request that no picture answers, which takes a minute (not with QUICK=1).
# That a file of anybody's but root is refused is not looked at here: the request is always this program's own. KEEP=<folder>: what came out stays there.
#   holds.sh planted <soft.dylib> [<words of a name>]    the plug-in with one mistake each, which this has to find
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
if [ "${1:-}" = planted ]; then
    soft="${2:?the V3D in software}"; only="${3:-}"; work="$(mktemp -d "${TMPDIR:-/tmp}/planted.XXXXXX")"; trap 'rm -rf "$work"' EXIT; missed=0; mkdir "$work/objects" "$work/programs"
    export QUICK=1; bash tools/holds.sh "$soft" > "$work/said.txt" 2>&1 || { echo "planted: FAILED: something is wrong without a mistake too: $(grep 'WRONG\|FAILED' "$work/said.txt" | head -2 | cut -c1-300)"; exit 1; }
    export WORK="$work" SDK="$(xcrun --sdk macosx --show-sdk-path)"
    compiles() { # <source> <object>
        xcrun clang -isysroot "$SDK" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -IBroadcomV3D71MTLDriver/mesa -Icompiler -c -o "$2" "$1"
    }
    export -f compiles; ls BroadcomV3D71MTLDriver/*.m BroadcomV3D71MTLDriver/*.c | xargs -P 4 -I{} bash -c 'compiles "$1" "$WORK/objects/$(basename "$1").o"' _ {}
    plant() { # <name> <file> <what is there> <what is there instead>
        case "$1" in *"$only"*) ;; *) return;; esac
        rm -rf "$work/v.bundle" "$work/changed"; cp -R build/BroadcomV3D71MTLDriver.bundle "$work/v.bundle"; cp -R "$work/objects" "$work/changed"
        python3 -I - "BroadcomV3D71MTLDriver/BroadcomV3D71$2" "$work/BroadcomV3D71$2" "$3" "$4" <<'P' || { echo "$1: FAILED: there is no such place any more"; missed=1; return; }
import sys
from_, to, old, new = sys.argv[1:]; text = open(from_).read()
if text.count(old) != 1: sys.exit(1)
open(to, "w").write(text.replace(old, new))
P
        compiles "$work/BroadcomV3D71$2" "$work/changed/BroadcomV3D71$2.o" || { echo "$1: FAILED: it does not compile"; missed=1; return; }
        xcrun clang -isysroot "$SDK" -mmacosx-version-min=26.5 -arch arm64 -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface -o "$work/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$work"/changed/*.o
        codesign -f -s - "$work/v.bundle" 2> /dev/null
        if V3DBUNDLE="$work/v.bundle" V3DCACHE="$work/programs" bash tools/holds.sh "$soft" > "$work/said.txt" 2>&1; then echo "$1: FAILED: nobody saw it"; missed=1; else echo "$1: seen: $(grep -m 1 WRONG "$work/said.txt" | cut -c1-230)"; fi
    }
    plant "the rows are told and not the copy" Texture.m "        BroadcomV3D71Untile(&tree, level, slice, 0, copy.contents, pixels.mutableBytes, (NSUInteger)tree.level[level].width * tree.pixelBytes);" "        for (NSUInteger y = 0, row = rowBytes(&root->_layout, 0), n = (NSUInteger)tree.level[level].width * tree.pixelBytes; y < tree.level[level].height; y++) { memcpy((uint8_t *)pixels.mutableBytes + y * n, root->_memory.bytes + root->_memoryOffset + y * row, n); }"
    plant "an old copy is told as it is" Texture.m "old ? @\"which is OLDER than the texture\"" "NO ? @\"which is OLDER than the texture\""
    plant "the sign of a nought counts" Told.m "*v = *v == 0x8000 ? 0 : *v;" ""
    plant "the sign of a nought counts, of 32 bits" Told.m "*v = *v == 0x80000000 ? 0 : *v;" ""
    plant "the last column is not looked at" Told.m "for (uint32_t x = 1; x < width; x++) {" "for (uint32_t x = 1; x + 1 < width; x++) {"
    plant "the last row is not looked at" Told.m "for (uint32_t y = 0; across && y < height; y++) {" "for (uint32_t y = 0; across && y + 1 < height; y++) {"
    plant "a run is one too long" Told.m "first, end - 1];" "first, end];"
    plant "the first number alone is compared" Told.m "case 8: memcpy(x, a, 8), memcpy(y, b, 8); break;" "case 8: memcpy(x, a, 2), memcpy(y, b, 2); break;"
    plant "that a sign turns is not said" Told.m "value, turns ? \"s\" : \"\"];" "value, \"\"];"
    plant "a surface is told" Told.m "texture.iosurface != NULL ? @\"it is a surface\" : isDrawnBy" "isDrawnBy"
    plant "what the same picture draws is told" Told.m "isDrawnBy(jobs, texture) ? @\"a pass of this picture draws into it\" : " ""
    plant "a picture that does not read it is told" Told.m "    if (word != NULL && held.count == 0) {" "    if (NO) {"
    plant "a picture of which nothing may be told takes the request" Told.m "    if (word != NULL && held.count == 0) {" "    if (word != NULL && held.count + holds.count == 0) {"
    plant "it is told a second time" Told.m "    if (word != NULL) {
        atomic_store(&gHolds, NULL);
    }" ""
    plant "any function's texture is told" Told.m " : ![draw->fragment containsString:@(word)])" " : NO)"
    exit $missed
fi
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/holds.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work/programs"; failed=0
xcrun metal -mmacosx-version-min=26.0 -o "$work/holds.metallib" tools/holds.metal
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -framework Foundation -framework Metal -framework IOSurface tools/holds.m "$soft" -o "$work/holds" 2>&1 | { grep -v "built for newer" || true; }
export V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" V3DPATCH="${V3DPATCH:-10}" V3DPERF=1 V3DLOG=1 V3DSTALE=5a
way() { # <name> <setting>...: the files that the plug-in writes go into its folder of programs
    local name="$1"; shift; mkdir -p "$work/$name/kept"
    env "$@" V3DCACHE="$work/$name/kept" V3DPICTURE="$work/$name/asked" perl -e 'alarm 300; exec @ARGV' "$work/holds" "$work/holds.metallib" "$work/$name" ${late[@]+"${late[@]}"} > "$work/$name/said" 2> "$work/$name/log" || { echo "holds: $name: FAILED: WRONG: $(tail -1 "$work/$name/said") $(tail -1 "$work/$name/log")"; failed=1; return; }
    local said; said="$(python3 -I tools/holds.py check "$work/$name/log" "$work/$name/notes")" || failed=1; echo "$said" | sed "s/^holds:/$name:/"
}
late=(); way plain X=1; way past V3DROWS=2 V3DSTRAIGHT=2; way caches V3DSOFTCACHES=1
late=(old); way old V3DSTRAIGHT=0 V3DHIDDEN=2 V3DCOVERED=2
if [ -z "${QUICK:-}" ]; then
    late=(late); way late X=1; line="$(grep -h "v3dpicture holds=" "$work/late/log" || true)"
    [[ "$line" == *"v3dpicture holds=glass: in 60 s no picture read such a texture, or none with so many passes. The last one: "*"not told, as it is a surface; "*"not told, as a pass of this picture draws into it" ]] || { echo "holds: late: WRONG: ${line:-no line}"; failed=1; }
fi
[ $failed = 0 ] && echo "holds: ok" || { echo "holds: FAILED"; exit 1; }
