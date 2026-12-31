#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# fill.sh <soft.dylib>: what another program draws into a surface, copied for sampling by the GPU (V3DFILL): tools/fill.m with the V3D in software, every pixel against what was written, some ways side by side: as it
# comes, and off (no copy may be the GPU's then); with small pictures from 4 KB on; the processor's caches apart from what the GPU reads (V3DSOFTCACHES=1), and memory that is used again full of nonsense (V3DSTALE);
# with the limit reached, and no surface giving its address back for another (tools/whocopies.sh has that); with passes that fail, and what rests then (tools/rests.c has the rule alone); and the line that V3DPERF=1 gives. KEEP=<folder>: what came out stays there.
#   fill.sh planted <soft.dylib> [<a pattern>]    the plug-in with one mistake each, which this has to find; with a pattern, as grep -E has them, only those whose names have it
# Software shows no times, nothing of the order in which processor and GPU see each other's writes, and not what the kext does for a program that ends while its job runs (tools/held.sh has that).
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
planted=""; [ "${1:-}" != planted ] || { planted=yes; shift; }
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/fill.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work/programs"
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations -framework Foundation -framework Metal -framework IOSurface tools/fill.m -o "$work/fill"
export V3DPATCH="${V3DPATCH:-10}"
run() { # <name> <setting>... -- <case>... (perl is the system's, which loses DYLD_INSERT_LIBRARIES: so it is set in there)
    local name="$1" code=0 with=(); shift
    while [ "$1" != -- ]; do with+=("$1"); shift; done; shift
    env V3DCACHE="$work/programs" V3DBUNDLE="$root/build/BroadcomV3D71MTLDriver.bundle" "${with[@]}" perl -e '$ENV{DYLD_INSERT_LIBRARIES} = shift; alarm 900; exec @ARGV' "$soft" "$work/fill" "$@" > "$work/$name.txt" 2> "$work/$name.log" || code=$?
    echo "$code" > "$work/$name.code"
}
way() { # as run, and says how it went
    local name="$1"; run "$@"
    local code jobs; code="$(cat "$work/$name.code")"; jobs="$(grep "^soft: .* jobs, " "$work/$name.log" | tail -1 || true)"
    if [ "$code" = 0 ] && [[ "$jobs" == *" 0 failed" ]]; then echo "$name: $(tail -1 "$work/$name.txt")"
    else echo "$name: FAILED: exit $code, ${jobs:-no line of the V3D in software}: $(tail -1 "$work/$name.txt")"; grep "WRONG" "$work/$name.txt" | cut -c1-300 | head -12 || true; grep "^soft: job .*[^e]$" "$work/$name.log" | grep -v ": done" | cut -c1-200 | head -3 || true; touch "$work/bad"; fi
}
if [ -n "$planted" ]; then
    only="${2:-}"; export WORK="$work" SDK="$(xcrun --sdk macosx --show-sdk-path)"; mkdir -p "$work/objects"
    compiles() { # <source> <object>
        xcrun clang -isysroot "$SDK" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -IBroadcomV3D71MTLDriver/mesa -Icompiler -c -o "$2" "$1"
    }
    export -f compiles; ls BroadcomV3D71MTLDriver/*.m BroadcomV3D71MTLDriver/*.c | xargs -P 4 -I{} bash -c 'compiles "$1" "$WORK/objects/$(basename "$1").o"' _ {}
    plant() { # <name> <"setting ... -- case ..."> [<file> <what is there> <what is there instead>]...
        [ -z "$only" ] || [[ "$1" =~ $only ]] || return 0
        local name="$1" how=() own; read -ra how <<< "$2"; shift 2
        own="$work/$(tr -c 'a-zA-Z0-9\n' - <<< "$name")"; mkdir -p "$own"; cp -R build/BroadcomV3D71MTLDriver.bundle "$own/v.bundle"; cp -R "$work/objects" "$own/objects"
        while [ $# -gt 0 ]; do
            local file="BroadcomV3D71$1"; [ -f "$own/$file" ] || cp "BroadcomV3D71MTLDriver/$file" "$own/$file"
            python3 -I - "$own/$file" "$2" "$3" <<'P' || { echo "$name: FAILED: there is no such place any more"; touch "$work/missed"; return 0; }
import sys
path, old, new = sys.argv[1:]; text = open(path).read()
if text.count(old) != 1: sys.exit(1)
open(path, "w").write(text.replace(old, new))
P
            [[ "$file" == *.h ]] || compiles "$own/$file" "$own/objects/$file.o" || { echo "$name: FAILED: it does not compile"; touch "$work/missed"; return 0; } # (a header goes before the source that takes it from beside it)
            shift 3
        done
        xcrun clang -isysroot "$SDK" -mmacosx-version-min=26.5 -arch arm64 -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface -o "$own/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$own"/objects/*.o
        codesign -f -s - "$own/v.bundle" 2> /dev/null
        local log; log="$(basename "$own")"; run "$log" V3DBUNDLE="$own/v.bundle" V3DSOFTCACHES=1 V3DSTALE=5a "${how[@]}"
        local code said; code="$(cat "$work/$log.code")"; said="$(grep -m 1 WRONG "$work/$log.txt" | cut -c1-260 || true)"
        if [ "$name" = none ]; then [ "$code" = 0 ] && echo "without a mistake: $(tail -1 "$work/$log.txt")" || { echo "without a mistake: FAILED: exit $code: $said"; touch "$work/missed"; }
        elif [[ "$name" == "enough: "* ]]; then [ "$code" = 0 ] && echo "$name: still right: $(tail -1 "$work/$log.txt")" || { echo "$name: FAILED: exit $code: $said"; touch "$work/missed"; }
        elif [ "$code" = 0 ]; then echo "$name: FAILED: nobody saw it"; touch "$work/missed"
        elif [ -n "$said" ]; then echo "$name: seen, $(grep -c ": WRONG: " "$work/$log.txt") times: $said"
        elif [ "$code" -gt 128 ]; then echo "$name: seen: the program ended with signal $((code - 128))"
        else echo "$name: FAILED: exit $code, and nothing was said: $(tail -1 "$work/$log.log" | cut -c1-200)"; touch "$work/missed"; fi
        rm -rf "$own/v.bundle" "$own/objects"
    }
    plants=0
    turn() { plant "$@" & plants=$((plants + 1)); [ $((plants % 3)) != 0 ] || wait; }
    turn none "-- turns planes drawn half during atonce pool argued givenup dies letgo"
    turn "an old picture stays: the change is not seen" "-- turns" Texture.m "BroadcomV3D71SameWrites(own->_writes, writes) && !doubtful && root->_buffer == nil" "!doubtful && root->_buffer == nil"
    turn "half a picture stays: the end of a write is not seen" "-- half" Copy.m ".ended = ended}" ".ended = 0}"
    turn "half a picture stays: what came while the copy was made counts for it" "-- during" Texture.m "    atomic_fetch_add_explicit(&fillCount, 1, memory_order_relaxed);" "    os_unfair_lock_lock(&own->_lock);
    own->_writes = BroadcomV3D71WritesOf(root->_surface);
    os_unfair_lock_unlock(&own->_lock);
    atomic_fetch_add_explicit(&fillCount, 1, memory_order_relaxed);"
    turn "the surface is given back before the GPU is done" "-- pool" CommandQueue.m "    [self takeLastTimes];
    _scheduled = scheduled;" "    [self takeLastTimes];
    _scheduled = scheduled;
    for (id surface in _surfaces) {
        IOSurfaceDecrementUseCount((__bridge IOSurfaceRef)surface);
    }
    _surfaces = nil;"
    turn "the caches are not cleaned before the job" "-- turns" RenderPass.m "                [self syncs:kept written:NO]; // drawn over, and not stored" ""
    turn "nobody holds a surface that the program lets go of" "-- letgo" Memory.m "        CFRetain(surface);
        BroadcomV3D71Memory *memory = [BroadcomV3D71Memory memoryForLaterWithBytes:bytes length:length device:device done:^{
            CFRelease(surface);
        }];" "        BroadcomV3D71Memory *memory = [BroadcomV3D71Memory memoryForLaterWithBytes:bytes length:length device:device done:nil];" CommandQueue.m "                [surfaces addObject:(__bridge id)surface];
" "" Copy.m "found->_surface = (IOSurfaceRef)CFRetain(surface);" "found->_surface = surface;" Copy.m "        CFRelease(_surface);" "" # (each of the three is enough)
    turn "a write whose program ended in it is not looked at" "-- dies" Copy.m ".begun = IOSurfaceGetSeed(surface), .ended = ended}" ".begun = ended, .ended = ended}"
    turn "the pass is not drawn, and counts" "-- turns" Texture.m "made = reaches && BroadcomV3D71MakesByGPU(root, &all);" "made = reaches;"
    short="V3DFILL=4096 FILLPICTURES=20" same="#import \"BroadcomV3D71Rests.h\""
    turn "a pass that failed counts as drawn" "$short -- accident" Together.m "    if (error != nil) {
        atomic_fetch_add" "    if (NO) {
        atomic_fetch_add"
    turn "one failure lets a shape rest" "$short -- accident" Rests.h "kRestAfter = 3" "kRestAfter = 1" Together.m "$same" "$same"
    turn "a success does not clear the count" "$short -- accident" Rests.h "        one->inRow = 0;" "" Together.m "$same" "$same"
    turn "the rest never ends" "$short -- inrow" Rests.h "place->until = now + kRestSecond" "place->until = UINT64_MAX" Together.m "$same" "$same"
    turn "another shape rests too" "$short -- inrow" Together.m "(uint64_t)(texture.width & 0x3fff) << 48 | " ""
    turn "nothing rests after three in a row" "$short -- always" Rests.h "place->until = now + kRestSecond" "place->until = 0" Together.m "$same" "$same"
    turn "want of room counts as a failure" "$short -- shortage" Together.m "return error.code == MTLCommandBufferErrorPageFault ||" "return YES || error.code == MTLCommandBufferErrorPageFault ||"
    turn "a pass that copies asks for no limit of its own" "$short -- small" RenderPass.m "!_brings ? BroadcomV3D71Rank() : kMostToBring |" "!_brings ? BroadcomV3D71Rank() :"
    turn "every pass asks for the short limit" "$short -- small" RenderPass.m "!_brings ? BroadcomV3D71Rank() : kMostToBring" "kMostToBring"
    turn "a pass that copies has its queue's low rank" "$short FILLLOW=1 -- small" RenderPass.m "(BroadcomV3D71Rank() == kBroadcomV3D71RankLow ? kBroadcomV3D71RankOrdinary : BroadcomV3D71Rank())" "BroadcomV3D71Rank()"
    # The driver keeps what it finds in an argument buffer, and counts as in use what a job keeps and what it samples: either is enough, and without both nothing says that the surface is in use
    unnamed="V3DFILL=4096 FILLSMALL=1 -- argued" sampled="job.sampled.count != 0 ? [job.resources arrayByAddingObjectsFromArray:job.sampled] ?: job.sampled : job.resources"
    kept="                texture = object;
                [kept addObject:object];"
    turn "enough: what is found in an argument buffer is kept, and what a job samples is not looked at" "$unnamed" CommandQueue.m "$sampled" "job.resources"
    turn "enough: what is found in an argument buffer is not kept, and what a job samples is looked at" "$unnamed" Arguments.m "$kept" "                texture = object;"
    turn "what a draw finds in an argument buffer is not in use" "$unnamed" CommandQueue.m "$sampled" "job.resources" Arguments.m "$kept" "                texture = object;"
    turn "a copy that was given up counts as made" "-- givenup" Copy.m "    _number++;
    _made = UINT64_MAX;" "    _number++;"
    turn "an address that was refused is never asked for again" "-- givenup" Texture.m "own->_noAddressUntil = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + kRestSecond" "own->_noAddressUntil = UINT64_MAX"
    turn "all of a surface is copied when only a part is old" "V3DFILL=4096 FILLSMALL=1 -- drawn" Texture.m "    if (parts || busy) {" "    if (busy) {"
    turn "a plane that begins anywhere is copied by the GPU" "V3DFILL=4096 FILLSMALL=1 -- planes" Texture.m "((uintptr_t)memory.contents + root->_memoryOffset) % 64 != 0 || " ""
    turn "half of the rows are copied" "-- turns" Texture.m "(uint32_t)root->_layout.height);
    if (((uintptr_t)" "(uint32_t)root->_layout.height / 2);
    if (((uintptr_t)"
    turn "the limit is not looked at" "V3DFILLMOST=40000000 V3DFILLRESTS=600000 -- limit" Texture.m "below:fillsMost()" "below:NSUIntegerMax"
    wait
    [ ! -e "$work/missed" ] && echo "fill: ok: each mistake was seen" || { echo "fill: FAILED: a mistake was not seen"; exit 1; }
    exit 0
fi
caches="V3DSOFTCACHES=1 V3DSTALE=5a"
way plain $caches -- & way off $caches V3DFILL=0 -- & way small $caches V3DFILL=4096 FILLSMALL=1 V3DSOFTAGAIN=1 -- small planes turns anew drawn half atonce pool argued givenup dies letgo threads leaves & way limit $caches V3DFILLMOST=40000000 V3DFILLRESTS=600000 -- limit & wait
way small-off V3DFILL=0 FILLSMALL=1 -- small & way back $caches V3DFILL=4096 FILLSMALL=1 FILLLOOSE=1 V3DGIVEBACKAT=3 FILLSEED=2 -- small planes turns anew drawn half threads &
way cached V3DCACHED=2 V3DFILL=4096 FILLSMALL=1 FILLSEED=3 -- small planes turns drawn half givenup threads & way own V3DOWNMEMORY=1 V3DFILL=4096 FILLSMALL=1 FILLSEED=4 V3DSOFTFILL=0x5a -- small turns drawn givenup & wait
way seed $caches V3DFILL=4096 FILLSMALL=1 FILLLOOSE=1 V3DSEEDONLY=1 -- turns anew planes & way patch7 $caches V3DPATCH=7 V3DFILL=4096 FILLSMALL=1 FILLSEED=5 -- small turns drawn &
way skips $caches FILLLOW=1 V3DSOFTSKIPS=1 V3DCOPIED=2 V3DJOINED=1 V3DWAITS=3 V3DFILL=4096 FILLSMALL=1 FILLSEED=6 -- small turns drawn half threads & way asynchronous $caches V3DASYNC=1 V3DFILL=4096 FILLSMALL=1 -- turns pool letgo & wait
xcrun clang -O2 -Wall -Wextra -Werror -IBroadcomV3D71MTLDriver -o "$work/rests" tools/rests.c
"$work/rests" > "$work/rests-rule.txt" && echo "rests.c: $(tail -1 "$work/rests-rule.txt")" || { echo "rests.c: FAILED"; grep WRONG "$work/rests-rule.txt" || true; touch "$work/bad"; }
fails="$caches V3DLOG=1 V3DFILL=4096"
way accident $fails -- accident & way inrow $fails -- inrow & way always $fails -- always & way shortage $fails -- shortage & wait
grep -hE "^fill: (accident: after|inrow: after|always: [0-9]+ pictures)" "$work"/{accident,inrow,always}.txt || true
way perf V3DPERF=1 -- rest & way perf-off V3DPERF=1 V3DFILL=0 -- rest & wait
# V3DPERF=1's line: so many copies by the GPU, or none and why
lines() { grep -h "v3dfill: surfaces copied by the GPU" "$work/$1.log" | sed 's/.*v3dfill:/v3dfill:/' | cut -c1-260; }
echo "perf: $(lines perf | tail -1)"; echo "perf-off: $(lines perf-off | tail -1)"
# lines in the log about failures: each of the first eight, and none of a shortage
for one in "accident 8" "inrow 3" "shortage 0"; do
    read -r name right <<< "$one"; n="$(grep -c "a pass that copies a texture for sampling failed" "$work/$name.log" || true)"
    [ "$n" = "$right" ] && echo "$name: $n lines about failures" || { echo "$name: FAILED: $n lines about failures, not $right"; touch "$work/bad"; }
done
lines perf | grep -qE "GPU in [0-9.]+ s: [1-9]" || { echo "perf: FAILED: the line has no copies by the GPU"; touch "$work/bad"; }
lines perf-off | grep -qE "GPU in [0-9.]+ s: 0, .*\(it is off\)" || { echo "perf-off: FAILED: the line does not say that it is off"; touch "$work/bad"; }
all="$(cat "$work"/*.txt | sed -nE 's/^fill: [a-zA-Z]+: [0-9]+ cases, ([0-9]+) pictures compared pixel by pixel, ([0-9]+) copied by the GPU.*/\1 \2/p' | awk '{a += $1; b += $2} END {print a " pictures compared pixel by pixel, " b " copied by the GPU"}')"
[ ! -e "$work/bad" ] && echo "fill: ok: $all" || { echo "fill: FAILED: $all"; exit 1; }
