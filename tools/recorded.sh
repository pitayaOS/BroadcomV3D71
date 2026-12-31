#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# recorded.sh <soft.dylib> [<log>...]: the pictures of WindowServer that logs with "v3dpicture" lines tell (BroadcomV3D71Told.h), each once, drawn again by functions of our own (tools/recorded.m) on the V3D in software (some draws have to be hidden there, BroadcomV3D71Hidden.h):
# each pass for itself with all of its draws (V3DHIDDEN=0), drawn together wherever it can be, and as it is without any variable. All of it has to be the same, bit for bit. Without a log: one picture that is made up, for tools/series.sh.
# SCALE=2: as a screen of twice the size has them. ROUNDS=<n, 2>. COUNT=1: nothing is drawn, which takes seconds; only what the tiles load and store is counted, and what that takes. (What goes by the
# clock, as that a picture which nobody samples for two seconds has its copy no longer, is then as on a real V3D; when all is drawn, large pictures take too long for it.) Beside that OBJECTS, SHIFT, FLIGHT
# and READCOPY of tools/recorded.m.
# (Passes that were recorded whole, with their programs and memory (V3DLISTS), are another thing: tools/replay.py runs such a chain in software, compares each pass with what the chip made of it, and
# shows what comes of a change at its end.)
# KEEP=<folder>: what was said stays there. Logs, and what is made of them, stay out of the repository: they hold what somebody's screen showed.
set -euo pipefail; cd "$(dirname "$0")/.."; soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; shift
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/recorded.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work/programs"
xcrun metal -mmacosx-version-min=26.0 -o "$work/recorded.metallib" tools/recorded.metal
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O2 -g -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal -framework IOSurface tools/recorded.m "$soft" -o "$work/recorded" 2>&1 \
    | { grep -v "built for newer" || true; }
python3 -I tools/recorded.py scenes "${SCALE:-1}" "$@" > "$work/scenes.txt"
export V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" V3DCACHE="${V3DCACHE:-$work/programs}" V3DSTALE=5a V3DSOFTSKIPS=1 V3DSOFTTILES="$([ -n "${COUNT:-}" ] && echo 2 || echo 1)"; failed=0
run() { # <name>
    perl -e 'alarm 590; exec @ARGV' "$work/recorded" "$work/recorded.metallib" "$work/${from:-scenes}.txt" "${ROUNDS:-2}" > "$work/$1.txt" 2> "$work/$1.log" || { echo "recorded: $1: FAILED: $(tail -1 "$work/$1.txt") $(tail -1 "$work/$1.log")"; failed=1; }
    [ -n "${COUNT:-}" ] || cmp -s "$work/${like:-apart}.txt" "$work/$1.txt" || { echo "recorded: $1: WRONG: other pictures than one after the other, the first: $(diff "$work/${like:-apart}.txt" "$work/$1.txt" | sed -n 's/^> *\([^ ]*\) .*/\1/p' | head -3 | tr '\n' ' ')"; failed=1; }
    echo "$1: $(grep '^recorded:' "$work/$1.log" | cut -c11-)"
}
# (V3DCOVERED=2: a picture that is made up is small, and few of its vertices would be looked at)
V3DCOPIED=0 V3DJOINED=0 V3DHIDDEN=0 run apart; V3DCOPIED=2 V3DWAITS=3 V3DCOVERED=2 run together; run plain
[ -z "${COUNT:-}" ] || python3 -I tools/recorded.py count "$work/apart.log" "$work/plain.log" "$work/together.log"
grep -q '^recorded: 0 passes' "$work/together.log" && { echo "recorded: FAILED: nothing was drawn together"; failed=1; }
[ -n "${COUNT:-}" ] || ! grep -q '^recorded:.*; 0 draws left out, 0 drawn around' "$work/together.log" || { echo "recorded: FAILED: nothing is hidden"; failed=1; }
if [ $# = 0 ]; then # whether it pays to draw what a glass looks at early, on a screen of 3840 x 2160, where the last pictures say nothing of this one: only counted. And each step of the glass that hides and comes back, and
    # some others of these pictures, drawn at a third of the size
    python3 -I tools/recorded.py dock 3840 > "$work/dock.txt"
    V3DSOFTTILES=2 V3DTOGETHER=1 "$work/recorded" "$work/recorded.metallib" "$work/dock.txt" 1 > /dev/null 2> "$work/dock.log" || { echo "recorded: dock: FAILED: $(tail -1 "$work/dock.log")"; failed=1; }
    python3 -I tools/recorded.py docked "$work/dock.log" || failed=1
    # Where a copy may not stay as it is for a pass that waits (V3DKEEPS=0), the wait of some ends behind the glass anyway, and nothing is drawn early for them
    V3DKEEPS=0 V3DSOFTTILES=2 V3DTOGETHER=1 "$work/recorded" "$work/recorded.metallib" "$work/dock.txt" 1 > /dev/null 2> "$work/dock-ends.log" || { echo "recorded: dock-ends: FAILED: $(tail -1 "$work/dock-ends.log")"; failed=1; }
    python3 -I tools/recorded.py docked "$work/dock-ends.log" apart || failed=1
    V3DPAYS=0 V3DSOFTTILES=2 V3DTOGETHER=1 "$work/recorded" "$work/recorded.metallib" "$work/dock.txt" 1 > /dev/null 2> "$work/dock-old.log" || true
    ! python3 -I tools/recorded.py docked "$work/dock-old.log" > /dev/null || { echo "recorded: FAILED: nobody sees that what the last passes drew decides"; failed=1; }
    python3 -I tools/recorded.py dock 1280 | awk '/^PICTURE/ { on = $2 ~ /^together-(slide-|window-[03]$|blurred-[03]$)|^(apart-whole|over)-0$/ } on' > "$work/slide.txt"
    from=slide like=slide-apart ROUNDS=1
    V3DCOPIED=0 V3DJOINED=0 V3DHIDDEN=0 run slide-apart; V3DCOPIED=2 V3DWAITS=3 V3DCOVERED=2 run slide-together; run slide-plain
    from= like= ROUNDS=
fi
if [ $# = 0 ]; then # and that nothing of this makes encoding long: 600 textures in a pass, in ms of the processor
    python3 -I tools/recorded.py many 600 > "$work/many.txt"
    encoding() { V3DCOPIED=$1 V3DJOINED=$1 V3DSOFTBREAK=5 TIMES=1 "$work/recorded" "$work/recorded.metallib" "$work/many.txt" 12 2> /dev/null | sed -n 's/^many.*encoding \([0-9.]*\) ms.*/\1/p' | sort -n | head -1; }
    without="$(encoding 0)"; with="$(encoding 1)"; echo "a pass with 600 textures: $with ms to encode, $without without all of this"
    awk -v a="$with" -v b="$without" 'BEGIN { exit !(a < 2 * b + 1) }' || { echo "recorded: FAILED: encoding a pass with many textures takes too long"; failed=1; }
fi
[ $failed = 0 ] && echo "recorded: ok: $(wc -l < "$work/plain.txt" | tr -d ' ') pictures" || exit 1
