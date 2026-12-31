#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# pace-turns.sh <folder for the results> <name> <command that drags the window for some 12 s>...: one window, with every draw and with hidden ones left out, by turns: 0 1 1 0 0 1 1 0, all within one start and one program.
# TURNS="0" makes only that one: do so first, and read its log with pacering.py before the others are made, as the reader rejects a whole turn of which the log lost one line.
# On a Pi in macOS, started with v3dperf=3 and bcm2712-display-pace=1, as root or whoever may read the log. For each turn: <name>-<turn>-hidden<0|1>-pace.txt, the display's record of its swaps, and
# <name>-<turn>-hidden<0|1>.log, the plug-in's of its pictures. Then on a Mac pacering.py reads the second (display=, others=); a reader for the first is not in this repository.
# At the end hidden painting is on again and nothing is recorded.
set -uo pipefail; to="${1:?a folder}"; name="${2:?a name}"; shift 2; [ $# -gt 0 ] || { echo "pace-turns.sh: which command drags?" >&2; exit 2; }; mkdir -p "$to"; f=/var/tmp/v3dpicture; n=0
[ ! -e /var/tmp/v3dperf ] || echo "pace-turns.sh: there is /var/tmp/v3dperf: a WindowServer that began with it measures as with v3dperf=1, and that is in the times (the END line says which it is)" >&2
case "$(sysctl -n kern.bootargs)" in *v3dperf=[123]*) ;; *) echo "pace-turns.sh: this start has no v3dperf=3: nobody will answer" >&2;; esac
ask() { echo "$1" > "$f.new" && mv "$f.new" "$f"; }
for h in ${TURNS:-0 1 1 0 0 1 1 0}; do n=$((n + 1)); at="$to/$name-$n-hidden$h"; began="$(date '+%Y-%m-%d %H:%M:%S')"
    ask "pace hidden=$h"; sleep 1; "$@" > "$at.txt" 2>&1; echo "exit $?" >> "$at.txt"
    ioreg -rc BroadcomBCM2712Display -d 1 -w 0 | grep -E '^[+]-o |"(Pace|Port|DisplayHeight)" =' > "$at-pace.txt" # at once: the display's record holds 512 swaps
    ps -Ao pid,time,comm | grep '[W]indowServer' >> "$at.txt"
    ask "pace end"; sleep 1; "$@" > /dev/null 2>&1 & drag=$!; sleep 6 # (noticed after the next picture: so something has to move. Then 512 pictures are some 170 to 250 lines, 7 to 10 ms apart)
    log show --start "$began" --style compact --predicate 'eventMessage CONTAINS "v3dpicture pace" OR eventMessage CONTAINS "v3dperf"' > "$at.log" 2>/dev/null; wait $drag
    echo "$name, turn $n, hidden=$h: $(grep -c 'v3dpicture pace' "$at.log") lines of the recorder; $(grep -o 'END [1-9][0-9]* pictures.*' "$at.log" | head -1 | grep . || echo 'NO END LINE: this turn cannot be read')"
done
ask "pace hidden=1"; sleep 1; ask "pace end"
