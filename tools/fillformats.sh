#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# fillformats.sh <soft.dylib>: tools/fillformats.m with the plug-in in build/ and the V3D in software: what another program wrote into a surface, copied for sampling by the GPU (V3DFILL=2: small ones too) and
# by the processor (V3DFILL=0), for every pixel format of a surface: the same bytes in both, and the surface's own, and no pass failed; the planes of films without V3DFILL; and tools/fillonpi.m, the program for a
# Pi, with one small size (ONPI=all: with all that it does on a Pi, some minutes). V3DPATCH=7: as a V3D 7.1.7. KEEP=<folder>: what came out stays there.
#   fillformats.sh planted <soft.dylib>    the plug-in with one mistake each, which both programs have to find, and without one, all beside each other (BESIDE=<how many at a time>). Of the bundle in build/ it
#                                          takes all but the program, which it builds itself
# What this V3D cannot show of a real one: its tile keeps 32 bits for each channel, whatever type the pass says that it holds. So a number of one byte, or of 32 bits, comes back as it was in whatever format it is
# moved, and what a real one does to a number on its way into 8 or 16 bits is not seen; nor whether type and format go together. A type's clamp is not looked at in a load, any address and any length of a line will
# do, and there are no caches between it and the processor. For all that tools/fillonpi.m runs on a Pi.
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
planted=""; [ "${1:-}" != planted ] || { planted=yes; shift; }
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/fillformats.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work"; work="$(cd "$work" && pwd)"
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O2 -g -fobjc-arc -fmodules -Wall -Wextra -Werror -Wno-unused-parameter -framework Foundation -framework Metal -framework IOSurface -IBroadcomV3D71MTLDriver \
    tools/fillformats.m BroadcomV3D71MTLDriver/BroadcomV3D71Tiling.m "$soft" -o "$work/fillformats"
bash tools/fillonpi.sh "$work"; lipo "$work/fillonpi" -thin arm64 -output "$work/fillonpi-arm64" # (a Mac may take the other half, for which there is no V3D in software)
export V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" V3DCACHE= V3DSTALE=5a V3DSTRAIGHT=0 V3DSOFTPOISON=1
one() { # <name> <V3DFILL, or - for none> [few | film]: 0 only if the last line is "fillformats: ok" and no job of the V3D's failed: the processor makes such a copy, and it is right
    local name="$1" how=(env "V3DFILL=$2") code=0; [ "$2" != - ] || how=(env -u V3DFILL); shift 2
    "${how[@]}" perl -e 'alarm 900; exec @ARGV' "$work/fillformats" "$work/$name.sums" "$@" > "$work/$name.txt" 2> "$work/$name.log" || code=$?
    [ "$(tail -1 "$work/$name.txt")" = "fillformats: ok" ] && grep -q "^on Broadcom" "$work/$name.txt" || code=$((code == 0 ? 1 : code))
    grep -q "^soft: [1-9][0-9]* jobs, 0 failed" "$work/$name.log" || { echo "FAILED: $(grep "^soft: .* jobs, " "$work/$name.log" || echo "no line of the V3D in software, exit $code")" >> "$work/$name.txt"; code=$((code == 0 ? 1 : code)); }
    return $code
}
onpi() { # <name>: tools/fillonpi.m as on a Pi, but for the sizes. 0 only if its last line begins with RIGHT and no job failed in either of its two runs
    local name="$1" code=0 sizes=(few); [ "${ONPI:-few}" = few ] || sizes=()
    env -u V3DFILL FILLSECONDS=1500 DYLD_INSERT_LIBRARIES="$soft" "$work/fillonpi-arm64" ${sizes[@]+"${sizes[@]}"} > "$work/$name.txt" 2> "$work/$name.log" || code=$?
    [[ "$(tail -1 "$work/$name.txt")" == "RIGHT: "* ]] && [ "$(grep -c "^soft: [1-9][0-9]* jobs, 0 failed" "$work/$name.log")" = 2 ] || code=$((code == 0 ? 1 : code))
    return $code
}
if [ -n "$planted" ]; then
    beside="${BESIDE:-$(($(sysctl -n hw.memsize) >> 30 >= 12 ? 6 : 3))}"; export SDK="$(xcrun --sdk macosx --show-sdk-path)" OBJECTS="$work/objects"; mkdir -p "$OBJECTS"; plants=0
    compiles() { # <source> <object>
        xcrun clang -isysroot "$SDK" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -IBroadcomV3D71MTLDriver/mesa -Icompiler -c -o "$2" "$1"
    }
    export -f compiles; ls BroadcomV3D71MTLDriver/*.m BroadcomV3D71MTLDriver/*.c | xargs -P "$beside" -I{} bash -c 'compiles "$1" "$OBJECTS/$(basename "$1").o"' _ {}
    sees() { # <name> <its log's name> <what has to stand in the text> <0 if the program found nothing>: whether a mistake was seen, for what it is
        if [ "$4" = 0 ]; then echo "$1: FAILED: nobody saw it"
        elif ! grep -q "$3" "$work/$2.txt"; then echo "$1: FAILED: it ended otherwise: $(tail -1 "$work/$2.txt" | cut -c1-300)"
        else echo "$1: seen: $(grep -m 1 "$3" "$work/$2.txt" | cut -c1-300)"; touch "$work/$2.seen"; fi
    }
    # <name>: without a mistake; or <name> <by which test> <file> <what is there> <what is there instead>. It says that it was seen, or FAILED; if it ends without a word, the count at the end is short.
    # by `own`: a texture of the program's own is copied by the other one.
    # by `bytes`: a copy that the GPU made has others, and both programs see it. By `film`: a film's plane is the processor's. By `wide`: wide colours, of which the program for a Pi knows what they have to be
    plant() {
        local name="$1" log own code; log="$(tr -c 'a-zA-Z0-9\n' - <<< "$name")"; own="$work/$log"; mkdir -p "$own"
        cp -R build/BroadcomV3D71MTLDriver.bundle "$own/v.bundle"; cp -R "$OBJECTS" "$own/objects"; mkdir -p "$own/v.bundle/Contents/MacOS"
        if [ $# = 5 ]; then
            python3 -I - "BroadcomV3D71MTLDriver/$3" "$own/$3" "$4" "$5" <<'P' || { echo "$name: FAILED: there is no such place any more"; return 0; }
import sys
path, to, old, new = sys.argv[1:]; text = open(path).read()
if text.count(old) != 1: sys.exit(1)
open(to, "w").write(text.replace(old, new))
P
            compiles "$own/$3" "$own/objects/$3.o" || { echo "$name: FAILED: it does not compile"; return 0; }
        fi
        xcrun clang -isysroot "$SDK" -mmacosx-version-min=26.5 -arch arm64 -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface -o "$own/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$own"/objects/*.o \
            && codesign -f -s - "$own/v.bundle" 2> /dev/null || { echo "$name: FAILED: it does not link"; return 0; }
        export V3DBUNDLE="$own/v.bundle"
        case "${2:-none}" in
        none) # all of the test, the films and the program for a Pi; and then a pass that fails, which both have to tell though the copy is right
            one "$log" 2 && echo "$name: ok: $(grep "^surfaces: " "$work/$log.txt")" && touch "$work/$log.seen" || echo "$name: FAILED: $(grep -m 3 FAILED "$work/$log.txt" | cut -c1-300)"
            one "$log-film" - film && echo "$name, films: ok: $(grep -c "the GPU copies the brightness, the GPU the colours" "$work/$log-film.txt") of 4 by the GPU alone" && touch "$work/$log-film.seen" \
                || echo "$name, films: FAILED: $(grep -m 3 FAILED "$work/$log-film.txt" | cut -c1-300)"
            onpi "$log-onpi" && echo "$name, for a Pi: ok: $(tail -1 "$work/$log-onpi.txt")" && touch "$work/$log-onpi.seen" || echo "$name, for a Pi: FAILED: $(tail -1 "$work/$log-onpi.txt" | cut -c1-300)"
            code=0; V3DSOFTFAIL=3:none one fails 2 few || code=$?; sees "a pass that fails" fails "pass of the GPU's failed" $code
            code=0; V3DSOFTFAIL=3:none onpi fails-onpi || code=$?; sees "a pass that fails, for a Pi" fails-onpi "^WRONG: copied by the GPU, .*the GPU's pass did not go$" $code;;
        bytes)
            code=0; one "$log" 2 few || code=$?; sees "$name" "$log" "are not the [st].*by the GPU" $code
            code=0; onpi "$log-onpi" || code=$?; sees "$name, for a Pi" "$log-onpi" "^WRONG: copied by the GPU, .* bytes are others, the first in pixel" $code;;
        wide)
            code=0; onpi "$log-onpi" || code=$?; sees "$name, for a Pi" "$log-onpi" "^WRONG: copied by the processor, RGB10A8_2P_XR10 (550), .* bytes are others, the first in pixel" $code;;
        own)
            code=0; one "$log" 2 few || code=$?; sees "$name" "$log" "a texture by its rows, .* 0 jobs of the GPU's, and the GPU was to make the copy" $code;;
        film)
            code=0; one "$log" - film || code=$?; sees "$name" "$log" "a film of 1920 x 1080 and 8 bits: a plane is the processor's" $code;;
        esac
        rm -rf "$own/v.bundle" "$own/objects"
    }
    turn() { while [ "$(jobs -rp | wc -l)" -ge "$beside" ]; do sleep 0.2; done; plant "$@" & }
    pass=BroadcomV3D71RenderPass.m; wants=$((5 + 5 * 2 + 4)) # what has to be seen: five things without a mistake, each mistake in the bytes by both programs, and the last four by one
    turn "without a mistake"
    turn "two bytes as one" bytes $pass "two = {MTLPixelFormatInvalid, V3D_OUTPUT_IMAGE_FORMAT_R16UI, V3D_INTERNAL_TYPE_16UI, 1" "two = {MTLPixelFormatInvalid, V3D_OUTPUT_IMAGE_FORMAT_R8UI, V3D_INTERNAL_TYPE_8UI, 1"
    turn "two bytes as a half" bytes $pass "two = {MTLPixelFormatInvalid, V3D_OUTPUT_IMAGE_FORMAT_R16UI, V3D_INTERNAL_TYPE_16UI, 1" "two = {MTLPixelFormatInvalid, V3D_OUTPUT_IMAGE_FORMAT_R16F, V3D_INTERNAL_TYPE_16F, 2"
    turn "four bytes as small floats" bytes $pass "kWord = {MTLPixelFormatInvalid, V3D_OUTPUT_IMAGE_FORMAT_R32UI, V3D_INTERNAL_TYPE_32UI, 1" "kWord = {MTLPixelFormatInvalid, V3D_OUTPUT_IMAGE_FORMAT_R11F_G11F_B10F, V3D_INTERNAL_TYPE_16F, 2"
    turn "eight bytes as halves" bytes $pass "eight = {MTLPixelFormatInvalid, V3D_OUTPUT_IMAGE_FORMAT_RGBA16UI, V3D_INTERNAL_TYPE_16UI" "eight = {MTLPixelFormatInvalid, V3D_OUTPUT_IMAGE_FORMAT_RGBA16F, V3D_INTERNAL_TYPE_16F"
    turn "red and blue change places on the way to the copy" bytes $pass ".memory_format = c->copyFormat, .height_in_ub_or_stride = c->copyHeight, .output_image_format = c->target->stored,
                .r_b_swap = c->target->swaps" ".memory_format = c->copyFormat, .height_in_ub_or_stride = c->copyHeight, .output_image_format = c->target->stored,
                .r_b_swap = true"
    turn "the alphas of a line's first 256 pixels for all" wide BroadcomV3D71Pixels.m "memcpy(own, alphas + first, here);" "memcpy(own, alphas, here);"
    turn "a program's own pictures are the processor's" own BroadcomV3D71Texture.m "    if (fills(root, own, parts && !isAllOf(root, lacks, lacking), busy)) {" "    if (root->_surface != NULL && fills(root, own, parts && !isAllOf(root, lacks, lacking), busy)) {"
    turn "all of a texture that is written at once counts as a part" own BroadcomV3D71Texture.m "parts && !isAllOf(root, lacks, lacking), busy" "parts, busy"
    turn "the colours of a film count as small" film BroadcomV3D71Texture.m "(NSUInteger)number : 1 << 19;" "(NSUInteger)number : 1 << 20;"
    wait
    seen="$(find "$work" -maxdepth 1 -name '*.seen' | wc -l | tr -d ' ')"
    [ "$seen" = $wants ] && echo "fillformats: ok: nine planted mistakes and a pass that fails are seen, six of them and the pass by the program for a Pi" || { echo "fillformats: FAILED: $seen of $wants are as they have to be"; exit 1; }
    exit 0
fi
bad=0
one gpu 2 & a=$!; one cpu 0 & b=$!; one film - film & c=$!; onpi onpi & d=$!
wait $a || bad=1; wait $b || bad=1; wait $c || bad=1; wait $d || bad=1
for name in gpu cpu film onpi; do
    echo "== $name"; cut -c1-600 "$work/$name.txt"
    [[ "$(tail -1 "$work/$name.txt")" == "fillformats: ok" || "$(tail -1 "$work/$name.txt")" == "RIGHT: "* ]] || { bad=1; tail -3 "$work/$name.log" | cut -c1-300; }
done
lines="$(wc -l < "$work/gpu.sums" | tr -d ' ')"
cmp "$work/gpu.sums" "$work/cpu.sums" || { echo "FAILED: other copies by the GPU than by the processor"; diff "$work/gpu.sums" "$work/cpu.sums" | head -6 || true; bad=1; }
grep -q "surfaces: [0-9]* copies, 0 by the GPU" "$work/cpu.txt" || { echo "FAILED: with V3DFILL=0 the GPU copies surfaces"; bad=1; }
[ $bad = 0 ] && echo "fillformats: ok, $lines copies are the same by the GPU and by the processor, and no pass failed" || { echo "fillformats: FAILED"; exit 1; }
