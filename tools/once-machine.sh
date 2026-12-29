#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# once-machine.sh <soft.dylib>: passes that are drawn as one (BroadcomV3D71Together.h), as a real V3D and a running system meet them, of which the V3D in software sees little by itself:
#   lists     each job's lists, command by command (tools/joined.py): nothing is left over from the pass before, one frame, one size of tiles
#   lengths   a job that ran out of memory for the tiles' lists begins with more the next time
#   time      passes that take the GPU long are not made one: other programs would wait for all of it
#   fails     after a job that failed, whoever samples the picture and whoever reads its memory see the same (tools/oncefails.m)
#   threads   four threads that read each other's pictures while they are drawn: nobody waits for ever, and nobody's own picture is spoiled (tools/oncethreads.m). Seldom, so a run without a mistake proves little
#   cost      what the processor has to do more for command buffers with 12 to 240 passes (tools/onceplan.m): no more for each pass of a long one than of a short one
# With words behind the name only these. Takes some eight minutes.
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; shift; words=" ${*:-lists lengths time fails threads cost} "; failed=0
work="$(mktemp -d "${TMPDIR:-/tmp}/once-machine.XXXXXX")"; trap 'rm -rf "$work"' EXIT; mkdir -p "$work/programs"
export V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" V3DCACHE="$work/programs" V3DSOFTSKIPS=1
xcrun metal -mmacosx-version-min=26.0 -o "$work/once.metallib" tools/once.metal
for program in once oncefails oncethreads onceplan; do
    xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -framework Foundation -framework Metal -framework IOSurface "tools/$program.m" "$soft" -o "$work/$program" 2>&1 | { grep -v "built for newer" || true; }
done
limit() { perl -e 'alarm 560; exec @ARGV' "$@"; }
wrong() { echo "once-machine: $1: FAILED: $2"; failed=1; }
if [[ $words == *" lists "* ]]; then
    for what in cases "random 977 60"; do
        read -r -a said <<< "$what"; mkdir "$work/lists"
        V3DLISTS="$work/lists" V3DCOPIED=2 V3DJOINED=1 V3DWAITS=3 V3DSTALE=5a V3DCOVERED=2 limit "$work/once" "$work/once.metallib" "$work/out" "${said[@]}" > "$work/said.txt" 2>&1 || wrong lists "$(tail -1 "$work/said.txt")"
        python3 tools/joined.py "$work/lists" || wrong lists "$what"
        rm -rf "$work/lists"
    done
fi
if [[ $words == *" lengths "* ]]; then
    # "forty" is one job of 32 passes and one of 8 in each picture, and the first of the first picture has too little memory: it is the 1st, and again the 2nd. The 4th is the same one of the second picture
    mkdir "$work/jobs"; ONCEPICTURES=2 V3DSOFTFAIL=1:full V3DSOFTJOBS="$work/jobs" limit "$work/once" "$work/once.metallib" "$work/out" cases forty > "$work/said.txt" 2>&1 || true
    read -r _ _ _ first <<< "$(sed -n 3p "$work/jobs/job-0002.txt")"; read -r _ _ _ later <<< "$(sed -n 3p "$work/jobs/job-0004.txt")"; rm -rf "$work/jobs"
    if [ $((16#$later)) -ge $((16#$first)) ]; then echo "once-machine: lengths: ok"; else wrong lengths "it took 0x$first bytes for the tiles' lists, and the same job of the next picture begins with 0x$later: it is sorted in vain each time"; fi
fi
if [[ $words == *" time "* ]]; then
    # Each job is said to take 50 ms. In "forty" are 40 passes into one picture: four of them are one as long as nothing is known, and then none
    V3DSOFTMICROS=50000 V3DTOGETHER=1 limit "$work/once" "$work/once.metallib" "$work/out" cases forty > "$work/said.txt" 2>&1 || wrong time "$(tail -1 "$work/said.txt")"
    many="$(grep -c 'together: TOGETHER P' "$work/said.txt" || true)"; alone="$(grep -c 'together: ALONE P' "$work/said.txt" || true)"
    if [ "$many" = 1 ] && [ "$alone" -gt 100 ]; then echo "once-machine: time: ok"; else wrong time "$many jobs of several passes that take 50 ms, and $alone of one"; fi
fi
if [[ $words == *" fails "* ]]; then V3DSTALE=5a V3DCOVERED=2 python3 tools/oncefails.py "$work/oncefails" "$work/once.metallib" || wrong fails "above"; fi
if [[ $words == *" threads "* ]]; then
    V3DCOPIED=0 V3DJOINED=0 limit "$work/oncethreads" "$work/once.metallib" 6 1 1280 > "$work/right" 2> /dev/null; right="$(sed 's/.*: //' "$work/right")"; bad=0; many=0
    for how in "1 1" "2 3" "0 3" "2 3" "0 3" "1 1"; do
        read -r c w <<< "$how"
        V3DCOPIED=$c V3DWAITS=$w limit "$work/oncethreads" "$work/once.metallib" 6 4 1280 > "$work/threads" 2> "$work/said.txt" || wrong threads "$(tail -1 "$work/said.txt")"
        many=$((many + $(grep -c thread "$work/threads" || true))); bad=$((bad + $(grep thread "$work/threads" | grep -vc "$right" || true)))
    done
    if [ $bad = 0 ]; then echo "once-machine: threads: ok, $many pictures"; else wrong threads "$bad of $many pictures are not what their own passes drew"; fi
fi
if [[ $words == *" cost "* ]]; then
    counts() { V3DCOPIED=$1 V3DJOINED=$1 V3DWAITS=$1 V3DSOFTBREAK=5 limit "$work/onceplan" "$work/once.metallib" "$2" 3 60 "${@:3}" 2> /dev/null | sed -n 's/.*the end \([0-9]*\) thousand.*/\1/p'; }
    for kind in screen apart; do
        for rounds in 4 20 80; do
            more=$((($(counts 1 $rounds $kind) - $(counts 0 $rounds $kind)) / (3 * rounds)))
            [ $rounds = 4 ] && short=$more
            echo "once-machine: cost: $kind, $((3 * rounds)) passes in a buffer: $more thousand instructions more for each"
        done
        [ $more -le $((2 * short)) ] || wrong cost "$kind: $more thousand instructions for each pass of a long buffer, and $short of a short one"
    done
fi
[ $failed = 0 ] && echo "once-machine: ok" || exit 1
