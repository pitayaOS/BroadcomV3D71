#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# films.sh <soft.dylib>: programs for the numbers that a film is drawn with (tools/films.m) by our plug-in on the V3D in software, for both chips: with such a program wherever
# there can be one (V3DKNOWNNOW), as the driver decides, and without any (V3DKNOWN=0). The pictures have to be the same bytes, whoever changes the numbers and when, and near those of
# this Mac's GPU. (V3DCOVERED=2: small as
# they are, what they cover is looked at, so that a load too few shows.) And it says which cases have to have such programs, how long they are, and which must have none. For a
# V3D: copy build/films there and run it with the metallib.
#
set -euo pipefail; unset V3DKNOWNNOW V3DKNOWN; cd "$(dirname "$0")/.."; [ $# = 1 ] || { sed -n '6,10p' "$0"; exit 2; }
work=build/films; rm -rf "$work"; mkdir -p "$work"; soft="$1"; failed=0
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/films.metallib" tools/films.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/films.m -o "$work/films"
"$work/films" "$work/films.metallib" "$work/mac" 2> "$work/mac.log" || { echo "films: FAILED on this Mac's own GPU"; exit 1; }
run() { # <name> <what the environment has>... -- [beside]
    local name="$1" with=(); shift
    while [ "$1" != -- ]; do with+=("$1"); shift; done; shift
    env "${with[@]}" V3DCOVERED=2 V3DLOG=1 V3DCACHE= V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/films" "$work/films.metallib" "$work/$name" "$@" \
        > "$work/$name.txt" 2> "$work/$name.log" || true
}
for chip in 10 7; do run "now-$chip" V3DKNOWNNOW=1 V3DPATCH=$chip --; run "off-$chip" V3DKNOWN=0 V3DPATCH=$chip --; done
# and once more with the lists that the GPU gets: a pass has to load as much and to have the same tiles as without such programs
mkdir -p "$work/lists-now" "$work/lists-off"
run listed-now V3DKNOWNNOW=1 V3DPATCH=10 V3DLISTS="$PWD/$work/lists-now" --; run listed-off V3DKNOWN=0 V3DPATCH=10 V3DLISTS="$PWD/$work/lists-off" --
for how in now off; do python3 tools/loads.py "$work/lists-$how"/job-*.txt > "$work/loads-$how.txt"; done
cmp "$work/loads-now.txt" "$work/loads-off.txt" || { echo "films: FAILED: passes load more or have other tiles with programs for known numbers"; diff "$work/loads-now.txt" "$work/loads-off.txt" | head -6 || true; failed=1; }
run beside V3DPATCH=10 -- beside; run beside-off V3DPATCH=10 V3DKNOWN=0 -- beside
# programs that go on to their end though no pixel is left
run whole V3DENDSEARLY=0 V3DPATCH=10 V3DKNOWN=0 --; run whole-now V3DENDSEARLY=0 V3DPATCH=10 V3DKNOWNNOW=1 --
python3 - "$work" <<'END' || failed=1
import os, re, sys
work, wrong = sys.argv[1], 0
def fail(text):
    global wrong
    wrong += 1
    print(f"films: FAILED: {text}")
def pictures(name):
    return {f: open(f"{work}/{name}/{f}", "rb").read() for f in sorted(os.listdir(f"{work}/{name}"))}
def programs(name):  # by case: how many instructions for how many
    found, now = {}, []
    for line in open(f"{work}/{name}.log", errors="replace"):
        made = re.search(r"with known numbers: (\d+) instructions for (\d+)", line)
        if made: now.append((int(made[1]), int(made[2])))
        if line.startswith("case "): found[line.split()[1]], now = now, []
    return found
mac = pictures("mac")
for chip in "10", "7":
    now, off, made = pictures(f"now-{chip}"), pictures(f"off-{chip}"), programs(f"now-{chip}")
    if len(now) != 112 or now.keys() != off.keys() or now.keys() != mac.keys(): fail(f"patch {chip}: {len(now)} and {len(off)} pictures of 112")
    for f in now:
        if now[f] != off.get(f): fail(f"{f}, patch {chip}: {sum(a != b for a, b in zip(now[f], off.get(f, b'')))} bytes are others with programs for known numbers")
        if f.startswith("odd"): continue  # (what each GPU makes of numbers that are none is its own)
        steps = [abs(a - b) for a, b in zip(now[f], mac[f])]  # (near black the screen's curve is steep: one pixel in thousands is further off)
        most, many = (255, 600) if f.startswith(("rim", "held")) else (40, 400) if f.startswith("glass") else (6, 20)  # (a line of two pixels: whether one is given up goes by the last digit)
        if max(steps) > most or sum(s > 1 for s in steps) > many: fail(f"{f}, patch {chip}: {sum(s > 1 for s in steps)} bytes are more than 1, at most {max(steps)}, from this Mac's GPU")
    # how many programs: one for numbers that stay, one for each set of them; none where the GPU alone knows the numbers
    want = {"same": 1, "bytes": 1, "ring": 1, "changes": 4, "last": 2, "late": 2, "blit": 3, "private": 0, "two": 2, "two-bytes": 2, "hands": 1, "kinds": 4, "drops": 2, "drops-late": 1, "early": 2, "early-late": 1, "odd": 1, "spare": 1,
            "glass": 1, "glass-gaps": 1, "glass-changes": 4, "glass-late": 1, "rim": 1, "rim-changes": 4, "rim-late": 1, "held": 1, "held-changes": 4, "held-late": 1}
    said = {name: len(p) for name, p in made.items()}
    if said != want: fail(f"patch {chip}: programs for known numbers: {said}, and not {want}")
    if any(p[0] * 4 > p[1] * 3 for name in ("same", "ring") for p in made.get(name, [])): fail(f"patch {chip}: they are hardly shorter: {made}")
    print(f"patch {chip}: {len(now)} pictures; with known numbers {', '.join(f'{a} instructions for {b}' for a, b in sorted(set(sum((made.get(name, []) for name in ('same', 'kinds', 'glass', 'rim', 'held')), []))))}")
beside, off, made = pictures("beside"), pictures("beside-off"), programs("beside")
if len(beside) != 48 or beside != off: fail("other pictures where the driver decides")
said = {name: len(p) for name, p in made.items()}
if said != {"same": 1, "bytes": 1, "ring": 1, "changes": 1}: fail(f"where the driver decides it makes {said}") # (of numbers that change only the first, which shows where they are)
for name in "whole", "whole-now":
    for f, bytes_ in pictures(name).items():
        if bytes_ != pictures("off-10").get(f): fail(f"{f}: other bytes where programs that give up their pixels go on to their end ({name})")
if any(programs(name) and any(programs(name).values()) for name in ("off-10", "off-7", "beside-off")): fail("V3DKNOWN=0 leaves some")
sys.exit(wrong != 0)
END
# Then the plug-in is broken on purpose, each time in one way, which has to be found: by other pictures than without such programs, or by more or fewer programs. PLANTED=no: without these.
# <name>@<file>@<what is there>@<and with the mistake>@<cases>@<how many programs there are for these if it is right>
planted=(
    'numbers are not looked at again when the job runs@BroadcomV3D71RenderPass.m@(draw->known == nil || numbersHold(draw, job.stored))@1@late glass-late held-late@4'
    'the last word is not compared@BroadcomV3D71KnownDraws.m@for (uint32_t from = 0; from < words; from += 16) {@for (uint32_t from = 0; from + 1 < words; from += 16) { if (words - from <= 16) { break; }@last@2'
    'what the short program does with its pixels is taken for what both do@BroadcomV3D71States.m@its->pixels = those->pixels;@@drops-late early-late@2'
    'what lies between halves counts@BroadcomV3D71KnownDraws.m@((programs->fragment_lower[word] >> shift & 1) != 0 ? 0xffffu : 0) | ((programs->fragment_upper[word] >> shift & 1) != 0 ? 0xffff0000u : 0)@~0u@glass-gaps@1'
    'the general programs way is not handed over@BroadcomV3D71Compiler.m@options.fragment_way = way;@@same glass rim@3'
    'numbers that the GPU writes are taken for known@BroadcomV3D71RenderPass.m@b->bytes != NULL && (stored == nil || !meets(b, stored))@b->bytes != NULL@hands@1'
)
plant() { # <number>
    local name file from to cases count folder="$work/planted$1" now; IFS=@ read -r name file from to cases count <<< "${planted[$1]}"
    rm -rf "$folder"; mkdir -p "$folder"; cp -R BroadcomV3D71MTLDriver "$folder/source"; cp -R "${V3DBUNDLE:-build/BroadcomV3D71MTLDriver.bundle}" "$folder/it.bundle"
    python3 -I - "$folder/source/$file" "$from" "$to" <<'END' || return 3
import sys
path, old, new = sys.argv[1:]; text = open(path).read()
if text.count(old) != 1: sys.exit(f"films.sh: {old!r} is there {text.count(old)} times")
open(path, "w").write(text.replace(old, new))
END
    xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O1 -w -fobjc-arc -fmodules -bundle -framework Foundation -framework Metal -framework IOKit \
        -framework IOSurface -IBroadcomV3D71 -I"$folder/source" -I"$folder/source/mesa" -Icompiler -o "$folder/it.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$folder"/source/*.m "$folder"/source/*.c || return 3
    codesign --force --sign - "$folder/it.bundle" 2> /dev/null
    V3DBUNDLE="$PWD/$folder/it.bundle" run "planted$1/pictures" CASES="$cases" V3DKNOWNNOW=1 V3DPATCH=10 --
    now="$(grep -c 'with known numbers' "$folder/pictures.log" || true)"; rm -rf "$folder/source" "$folder/it.bundle"
    [ "$(ls "$folder/pictures" | wc -l)" -gt 3 ] || return 3
    [ "$now" = "$count" ] || { echo "$now programs and not $count"; return 0; }
    for one in "$folder"/pictures/*; do cmp -s "$one" "$work/off-10/$(basename "$one")" || { echo "other pictures"; return 0; }; done
    return 1
}
if [ "${PLANTED:-yes}" != no ] && [ $failed = 0 ]; then
    for ((k = 0; k < ${#planted[@]}; k += 3)); do
        running=()
        for ((n = k; n < k + 3 && n < ${#planted[@]}; n++)); do plant "$n" > "$work/planted$n.said" 2>&1 & running+=("$!"); done
        n=$k
        for one in "${running[@]}"; do
            if wait "$one"; then echo "planted: ${planted[$n]%%@*}: found, by $(tail -1 "$work/planted$n.said")"; else echo "planted: ${planted[$n]%%@*}: NOT FOUND, or not planted: $(tail -1 "$work/planted$n.said" | cut -c1-200)"; failed=1; fi
            n=$((n + 1))
        done
    done
fi
[ $failed = 0 ] && echo "films: ok" || { echo "films: FAILED"; exit 1; }
