#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# filmlife.sh <soft.dylib> [<case> <pictures>]: cases of tools/filmlife.m in the software V3D, all of them if none is named, with programs for known numbers where the driver makes them and
# without any (V3DKNOWN=0): the pictures have to be the same, only so many such programs may be made, however often the numbers are others, and the folder of kept programs has the same files.
#
set -euo pipefail; unset V3DKNOWNNOW V3DKNOWN; cd "$(dirname "$0")/.."; [ $# = 1 ] || [ $# = 3 ] || { sed -n '6,8p' "$0"; exit 2; }
soft="$1"; all=build/filmlife.d; mkdir -p "$all"
xcrun metal -w -mmacosx-version-min=26.0 -o "$all/films.metallib" tools/films.metal
xcrun clang -fobjc-arc -O1 -g -Wall -Wextra -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/filmlife.m -o build/filmlife
try() { # <case> <pictures>
    local work="$all/$1" how; rm -rf "$work"; mkdir -p "$work/kept-on" "$work/kept-off"
    for how in on off; do
        with=(V3DCACHE="$PWD/$work/kept-$how"); [ $how = on ] || with+=(V3DKNOWN=0)
        env "${with[@]}" V3DLOG=1 V3DPATCH=10 V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" build/filmlife "$all/films.metallib" "$1" "$2" \
            > "$work/$how.txt" 2> "$work/$how.log" || echo "filmlife: FAILED: $1 ended early"
    done
    python3 - "$work" "$1" <<'END'
import os, re, sys
work, case = sys.argv[1:]
# One pipeline makes a program after 50 ms of drawing, the next after 200, 800 ...: these runs are short. "threads" has ten sets of numbers that come back, "twins" two pipelines, and "short" one after
# the other, each of which may make one as soon as it has drawn enough
MOST = {"scenes": 4, "middle": 3, "twins": 5, "threads": 5, "short": 40}
def lines(how): return {l.split()[0]: l.split()[1:] for l in open(f"{work}/{how}.txt")}
on, off = lines("on"), lines("off")
others = [name for name in off if on.get(name) != off[name]]
made = open(f"{work}/on.log", errors="replace").read().count("with known numbers")
kept = [set(os.listdir(f"{work}/kept-{how}")) for how in ("on", "off")]
grown = [float(x) for x in re.findall(r"at the end (-?[\d.]+) MB more", open(f"{work}/on.log", errors="replace").read())]
bad = bool(others) or on.keys() != off.keys() or not on or made > MOST[case] or kept[0] != kept[1]
print(f"{case}: {'FAILED: ' if bad else ''}{len(on)} pictures, {len(others)} others with programs for known numbers{' (' + others[0] + ')' if others else ''}; {made} such programs, "
      f"at most {MOST[case]}; {len(kept[0])} files kept and {len(kept[1])} without them; {grown[-1] if grown else '?'} MB more in memory")
sys.exit(bad)
END
}
failed=0
if [ $# = 3 ]; then try "$2" "$3" || failed=1
else for one in "scenes 280" "middle 60" "twins 60" "threads 40" "short 140"; do try ${one% *} ${one#* } || failed=1; done; fi
[ $failed = 0 ] && echo "filmlife: ok" || { echo "filmlife: FAILED"; exit 1; }
