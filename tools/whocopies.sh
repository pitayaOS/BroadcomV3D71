#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# whocopies.sh <soft.dylib>: who copies a picture for sampling, the GPU or the processor (tools/whocopies.m has the cases), by the plug-in in build/ with the V3D in software; and tools/sooner.c, the rule for it alone.
# KEEP=<folder>: what came out stays there.
#   whocopies.sh planted <soft.dylib> [<words of a name>]    the plug-in with one mistake each, which this has to find (BESIDE=<how many at a time>). Of the bundle in build/ it takes all but the program, which it
#                                                            builds itself
# Software shows no times of a V3D's: here they are what tools/beside.h says, and whether the numbers there and in BroadcomV3D71Together.m are right for the chip is not looked at.
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
planted=""; [ "${1:-}" != planted ] || { planted=yes; shift; }
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; only="${2:-}"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/whocopies.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work"; work="$(cd "$work" && pwd)"
xcrun metal -mmacosx-version-min=26.0 -o "$work/whocopies.metallib" tools/whocopies.metal
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O2 -g -fobjc-arc -fmodules -Wall -Wextra -Werror -Wno-unused-parameter -framework Foundation -framework Metal -framework IOSurface -IBroadcomV3D71MTLDriver tools/whocopies.m "$soft" -o "$work/whocopies" 2>&1 \
    | { grep -v "built for newer" || true; }
export V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" V3DCACHE= V3DSTALE=5a
ways="beside changes whoever-n whoever-0 weighs scroll room held crowd"
way() { # <name of a way> <log>: 0 if it went well, on our device, and no job failed
    local log="$2" with=() what="${1%%-*}" code=0
    case "$1" in
    beside | changes) with=(V3DSOONER=1 V3DSOFTCLOCK=0);;
    whoever-n) with=(V3DSOONER=1 V3DSOFTCLOCK=0 V3DFILL=2);;
    whoever-0) with=(V3DSOONER=0 V3DSOFTCLOCK=0);;
    weighs) with=(V3DSOONER=1 V3DSOFTCLOCK=0 V3DPERF=1 V3DPICTURE="$log.ask");;
    scroll) with=(V3DFILLMOST=83886080 V3DSOFTCLOCK=0);;
    room) with=(V3DFILLMOST=20000000 V3DFILLRESTS=400);;
    held) with=(V3DFILLMOST=20000000 V3DFILLRESTS=0);;
    crowd) with=(V3DFILLMOST=10000000 V3DFILLRESTS=0);;
    esac
    env "${with[@]}" perl -e 'alarm 300; exec @ARGV' "$work/whocopies" "$work/whocopies.metallib" "$what" > "$log.txt" 2> "$log.log" || code=$?
    [ "$(tail -1 "$log.txt")" = "$what: ok" ] && grep -q "^on Broadcom" "$log.txt" && grep -q "^soft: [1-9][0-9]* jobs, 0 failed" "$log.log" || code=$((code == 0 ? 1 : code))
    if [ "$1" = weighs ]; then # the told pictures have a line for each copy
        for one in "GPU (sooner): 32400.0 KB of 3840 x 2160, format 70, surface [0-9]*, in [0-9.]* ms, of which the GPU worked 51.00" "processor (slow): 32400.0 KB of 3840 x 2160, format 70, surface [0-9]*, in 1[5-9]" \
            "processor (line): 32400.0 KB of 3840 x 2160, format 70, surface [0-9]*, in 1[5-9]" "processor (small): 256.0 KB of 256 x 256, format 70, surface [0-9]*, in "; do
            grep -q "v3dpicture .*COPIED by the $one" "$log.log" || { echo "FAILED: no line says: COPIED by the $one" >> "$log.txt"; code=1; }
        done
    fi
    return $code
}
if [ -n "$planted" ]; then
    beside="${BESIDE:-3}"; export SDK="$(xcrun --sdk macosx --show-sdk-path)" OBJECTS="$work/objects"; mkdir -p "$OBJECTS"
    compiles() { # <source> <object>
        xcrun clang -isysroot "$SDK" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -IBroadcomV3D71MTLDriver/mesa -Icompiler -c -o "$2" "$1"
    }
    export -f compiles; ls BroadcomV3D71MTLDriver/*.m BroadcomV3D71MTLDriver/*.c | xargs -P "$beside" -I{} bash -c 'compiles "$1" "$OBJECTS/$(basename "$1").o"' _ {}
    plant() { # <name> <a way of the above> <what it has to say> [<file, and the source that has it if it is a header> <what is there> <what is there instead>]
        local name="$1" log own file code=0; log="$(tr -c 'a-zA-Z0-9\n' - <<< "$name")"; own="$work/$log"; mkdir -p "$own"
        cp -R build/BroadcomV3D71MTLDriver.bundle "$own/v.bundle"; cp -R "$OBJECTS" "$own/objects"; mkdir -p "$own/v.bundle/Contents/MacOS"
        file="BroadcomV3D71${4%% *}"
        python3 -I - "BroadcomV3D71MTLDriver/$file" "$own/$file" "$5" "$6" <<'P' || { echo "$name: FAILED: there is no such place any more"; return 0; }
import sys
path, to, old, new = sys.argv[1:]; text = open(path).read()
if text.count(old) != 1: sys.exit(1)
open(to, "w").write(text.replace(old, new))
P
        if [ "${4#* }" != "$4" ]; then cp "BroadcomV3D71MTLDriver/BroadcomV3D71${4#* }" "$own/"; file="BroadcomV3D71${4#* }"; fi # (a source finds the headers beside it first)
        compiles "$own/$file" "$own/objects/$file.o" || { echo "$name: FAILED: it does not compile"; return 0; }
        xcrun clang -isysroot "$SDK" -mmacosx-version-min=26.5 -arch arm64 -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface -o "$own/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$own"/objects/*.o \
            && codesign -f -s - "$own/v.bundle" 2> /dev/null || { echo "$name: FAILED: it does not link"; return 0; }
        V3DBUNDLE="$own/v.bundle" way "$2" "$work/$log" || code=$?
        if [ $code = 0 ]; then echo "$name: FAILED: nobody saw it"
        elif ! grep -qE "FAILED: .*($3)" "$work/$log.txt"; then echo "$name: FAILED: it ended otherwise: $(tail -1 "$work/$log.txt" | cut -c1-200)"
        else echo "$name: seen: $(grep -m 1 -E "FAILED: .*($3)" "$work/$log.txt" | cut -c1-230)"; touch "$work/$log.seen"; fi
        rm -rf "$own/v.bundle" "$own/objects"
    }
    plants=0
    turn() { case "$1" in *"$only"*) ;; *) return 0;; esac; while [ "$(jobs -rp | wc -l)" -ge "$beside" ]; do sleep 0.2; done; plant "$@" & plants=$((plants + 1)); }
    other="does not decide as the rule does"
    turn "what the GPU's copies waited is not kept" beside "$other" Together.m "(double)(now - began) / 1000, job->_took);" "job->_took, job->_took);"
    turn "how long the GPU worked is not kept" beside "$other" Together.m "(double)(now - began) / 1000, job->_took);" "(double)(now - began) / 1000, 2.75 * BroadcomV3D71CountCells(cells));"
    turn "what the processor took is not kept" beside "$other" Texture.m "    if (!parts && root.lacksByCells) { // all of one that the GPU may make as well" "    if (NO) {"
    turn "the GPU is not asked while the processor copies" beside "$other" Together.m "    asksGPU((BroadcomV3D71Device *)texture.device);" ""
    turn "the picture waits for what the GPU is asked" beside "$other" Together.m "    dispatch_async(queue, ^{" "    dispatch_sync(queue, ^{"
    turn "how much the processor's time is to count is not looked at" weighs "sooner=1000: the GPU was to copy" Together.m "byProcessor(texture, cells) * weight() / 100, takes" "byProcessor(texture, cells), takes"
    turn "a copy is told with another reason" weighs "no line says: .*small" Texture.m "\"off\", \"small\"" "\"small\", \"off\""
    turn "what this program's other jobs waited is not kept" changes "$other" CommandQueue.m "        BroadcomV3D71JobTook(until - from, result->binMicroseconds + result->renderMicroseconds);" ""
    turn "it counts for tools too" whoever-n "is not to count here" Together.m "        tools = fill != NULL && atol(fill) > 1;" "        tools = NO;"
    turn "a page that is scrolled uses up all addresses" scroll "not all of a scrolled page" Memory.m "        if (longest == nil) {" "        if (YES) {"
    turn "no surface gives its address back" room "when the first has rested" Memory.m "        if (longest == nil) {" "        if (YES) {"
    turn "the one that was copied last gives its address back" room "which was copied after the third" Memory.m "|| its < since)" "|| its > since)"
    turn "one that has just been copied gives its address back" room "just after them|at once" Memory.m "now >= its + rests &&" ""
    turn "what was given back still counts" room "when the first has rested" Memory.m "        freePiece(_device.connection, &piece);
        [_device wrapped:-(int64_t)_length];" "        freePiece(_device.connection, &piece);"
    turn "a surface without a texture keeps its address though there is no room" room "has no texture any more" Memory.m "            more = _waiting.count != 0;" "            more = NO;"
    turn "a surface that is drawn into gives its address back" held "what was drawn is not there|the pass failed" Memory.m "    _others = _others || gCopying != self;" ""
    turn "a surface gives its address back while a pass copies it" crowd "passes that copy have failed" Memory.m "!_others && _copying == 0;" "!_others;"
    wait
    seen="$(find "$work" -maxdepth 1 -name '*.seen' | wc -l | tr -d ' ')"
    [ "$seen" = $plants ] && [ $plants != 0 ] && echo "whocopies: ok: $plants planted mistakes are seen" || { echo "whocopies: FAILED: $seen of $plants mistakes are seen"; exit 1; }
    exit 0
fi
bad=0
xcrun clang -O2 -Wall -Wextra -Werror -IBroadcomV3D71MTLDriver -o "$work/sooner" tools/sooner.c && "$work/sooner" > "$work/sooner.txt" && echo "sooner.c: $(tail -1 "$work/sooner.txt")" || { echo "sooner.c: FAILED"; grep WRONG "$work/sooner.txt" || true; bad=1; }
for name in $ways; do # one after the other, as in some of them the real time counts
    echo "== $name"; way "$name" "$work/$name" || { bad=1; tail -3 "$work/$name.log" | cut -c1-300; }
    cut -c1-300 "$work/$name.txt"
done
[ $bad = 0 ] && echo "whocopies: ok" || { echo "whocopies: FAILED"; exit 1; }
