#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# once.sh <new folder>: a visit to a Pi under Linux for passes that are drawn as one (BroadcomV3D71Together.h), as make.sh makes others. Into <new folder>/right and <new folder>/times, each of
# which is run by itself on the Pi: timeout -k 5 300 python3 visit-linux.py . It uses no Pi, and everything in them is made up (tools/once.m, tools/recorded.py without a log).
#   right   cases of tools/once.m, each pass for itself ("-apart") and as one ("-as-one"): every byte that a job may write is compared. Is a list that joins passes right on a V3D, and the store into the
#           copy alone, and the pass without draws that brings tiles? Where "-apart" is wrong too it is no matter of joining
#   times   a large window dragged at 3840 x 2160, one picture, three ways, each job five times: the least time of each. Nothing is compared
# once.sh <new folder> hidden: the same for draws that a later one covers (BroadcomV3D71Hidden.h), passes drawn as one where they can be:
#   right   cases of tools/hidden.m, with all draws ("-all", V3DHIDDEN=0) and without those that nobody sees, or around what covers them ("-hidden", V3DHIDDEN=2: wherever it can be, whatever it costs)
#   times   the large window, with all draws and as the driver itself decides it; also without the colour that lives in the tiles alone
# As the kext does it, groups of tiles without anything in them are left out (shorten.py): else the passes for themselves would take far longer under Linux than in macOS.
#   V3DPATCH=10   V3DSOFTBASE=10000000: Linux may have its buffer at 0xc780000, and the jobs' memory has to begin behind that
#   CASES="forty again"   these cases of tools/once.m or tools/hidden.m alone
#   ATONCE=4   so many scenes are made side by side; <new folder>/work takes some 20 GB, and is not needed on the Pi
set -euo pipefail
V="${1:?a new folder}"; about="${2:-once}"; [ "$about" = once ] || [ "$about" = hidden ] || { echo "once.sh: once or hidden, and not $about" >&2; exit 2; }; mkdir "$V"; V="$(cd "$V" && pwd)"; cd "$(dirname "$0")/../.."
export V3DPATCH="${V3DPATCH:-10}" V3DSOFTBASE="${V3DSOFTBASE:-10000000}" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"
soft="$PWD/build/soft"; mkdir -p "$V/work" "$V/right/jobs" "$V/times/jobs"
python3 -B tools/visit/noticed.py # (whether a byte that is really wrong is noticed)
flags=(-mmacosx-version-min=26.5 -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -framework Foundation -framework Metal -framework IOSurface)
for t in "$about" recorded; do
    xcrun metal -mmacosx-version-min=26.0 -o "$V/work/$t.metallib" "tools/$t.metal"
    xcrun clang "${flags[@]}" "tools/$t.m" "$soft/soft.dylib" -o "$V/work/$t" 2>&1 | { grep -v "built for newer" || true; }
done
xcrun clang -O2 -Wall -IBroadcomV3D71 -c tools/visit/job.c -o "$V/work/job.o"
u=build/mesa/out/src
xcrun clang "$V/work/job.o" "$soft/softgpu.o" "$soft/blocks.o" "$soft/tiling.o" $u/broadcom/qpu/libbroadcom_qpu.a $u/util/libmesa_util.a $u/util/libmesa_util_simd.a $u/c11/impl/libmesa_util_c11.a \
    -framework Foundation -lz -o "$V/work/job"

# The window: tools/recorded.py's own picture, its screen made 3840 x 2160 and the window in front 2,928 x 1,564, by pulling apart what lies right of 1010 and below 850. The corners keep their size.
python3 -I - "$V/work/window.txt" <<'P'
import subprocess, sys
x = lambda v: v + 2240 if v > 1010 else v
y = lambda v: v + 960 if v > 850 else v
box = lambda b: [x(b[0]), y(b[1]), x(b[2]), y(b[3])]
out, screens, on = [], set(), False
for line in subprocess.run([sys.executable, "-I", "tools/recorded.py", "scenes", "2"], capture_output=True, text=True, check=True).stdout.splitlines():
    w = line.split()
    if w[0] == "PICTURE": screens = set()
    if w[0] == "TEXTURE" and w[2:4] == ["1600", "1200"]:
        w[2:4] = ["3840", "2160"]
        screens.add(w[1])
    if w[0] == "PASS":
        on = w[1] in screens
        if on: w[3:5] = ["3840", "2160"]
    if w[0] == "DRAW":
        n = [int(v) for v in w[2:]]
        quads = n[6]
        head, boxes, rest = n[:2] + box(n[2:6]) + [quads], [n[7 + 4 * k:11 + 4 * k] for k in range(quads)], n[7 + 4 * quads:]
        if on: boxes = [box(b) for b in boxes]
        looks, k = [rest[0]], 1
        for _ in range(rest[0]):
            looks.append(rest[k])
            for q in range(quads):
                b = rest[k + 1 + 4 * q:k + 5 + 4 * q]
                looks += box(b) if str(rest[k]) in screens else b
            k += 1 + 4 * quads
        w = w[:2] + [str(v) for v in head + [v for b in boxes for v in b] + looks]
    out.append(" ".join(w))
open(sys.argv[1], "w").write("\n".join(out) + "\n")
P

apart=(V3DCOPIED=0 V3DJOINED=0 V3DWAITS=0) one=(V3DCOPIED=2 V3DJOINED=1 V3DWAITS=3) plain=(V3DCOPIED=1 V3DJOINED=1 V3DWAITS=1)
draws=("$V/work/recorded" "$V/work/recorded.metallib" "$V/work/window.txt" 2)
made() { # <right|times> <scene> -- <setting>... -- <program> <argument>...: its jobs into the folder
    local set="$1" name="$2"; shift 3; local env=(); while [ "$1" != -- ]; do env+=("$1"); shift; done; shift
    local to="$V/work/$name" lists="$V/work/$name-lists" more=(); mkdir "$to" "$lists" "$V/$set/jobs/$name"
    env "${env[@]}" V3DCACHE= V3DSTALE=5a V3DCOVERED=2 V3DSOFTSKIPS=1 V3DSOFTJOBS="$to" V3DLISTS="$lists" V3DBASE=0x1000000 V3DSOFTLOG=1 "$@" > "$to/said.txt" 2>&1 || { echo "$name: FAILED: $(tail -1 "$to/said.txt")"; return 1; }
    ! grep -q "soft: job .*: [^d]" "$to/said.txt" || { echo "$name: FAILED: $(grep "soft: job .*: [^d]" "$to/said.txt" | head -1)"; return 1; }
    if [ "$set" = times ]; then # of the pictures that were drawn the last alone: there everything is as it is all the time that a window moves (the first ones fill the textures)
        more=(--times --from "$(awk '/^PICTURE/ { first = done + 1 } /^soft: job [0-9]+, / { done = $3 + 0 } END { print first + 0 }' "$to/said.txt")")
    fi
    local said; said="$(python3 -B tools/visit/shorten.py "$to"/job-*.txt --lists "$lists" --left "$to/left.txt" ${more[@]+"${more[@]}"})" || { echo "$name: FAILED: $said"; return 1; }
    [ -s "$to/left.txt" ] || { echo "$name: FAILED: no job is left"; return 1; }
    local f
    [ "$set" = times ] || python3 -B tools/visit/meaning.py "$to"/job-*.txt --lists "$lists" || return 1
    # as measured on a V3D 7.1.10, for passes by themselves as well: 2 steps of 8 bits here and there, where draws are blended, and 0.00195 of a half
    if [ "$set" = right ]; then while IFS= read -r f; do echo "limits 2 0.002" >> "$to/$f"; done < "$to/left.txt"; fi
    while IFS= read -r f; do gzip -c "$to/$f" > "$V/$set/jobs/$name/$f.gz" || return 1; done < "$to/left.txt"
    (cd "$to" && xargs awk '($1 == "span" || $1 == "own") { print $2, $3 }' < left.txt) | sort -u | python3 -I -c 'import sys; print(max(sum(int(w, 16) for w in l.split()) for l in sys.stdin))' > "$V/work/$name.end" || return 1
    echo "$name: $said; $(grep -h '^once:\|^hidden:\|^recorded:' "$to/said.txt" | tail -1)"
}
tried() { # <right|times> <scene>: its jobs once more from their files alone, as the Pi will have them
    local at="$V/work/tried-$2"; mkdir "$at"; ln -s "$V/$1/jobs" "$at/jobs"
    { sed 's/^seconds .*/seconds 3600/' "$V/$1/plan.txt" | head -4; grep "^$2 " "$V/$1/plan.txt"; } > "$at/plan.txt"
    python3 -B tools/visit/visit-linux.py "$at" --pretend "$V/work/job" > "$at/all.txt" 2>&1 || { echo "$2: FAILED: from their files alone some jobs give other bytes: $(grep -v ': RIGHT: ' "$at/all.txt" | tail -2 | head -1 | cut -c1-300)"; return 1; }
    grep "^$2: " "$at/all.txt" | cut -d. -f1
}
export V soft; atonce="${ATONCE:-4}"; bad="$V/work/bad"; : > "$bad"
start() { while [ "$(jobs -rp | wc -l)" -ge "$atonce" ]; do sleep 0.2; done; { "$@" || echo "$*" | cut -c1-80 >> "$bad"; } & }
over() { wait; [ ! -s "$bad" ] || { echo "once.sh: FAILED: $(wc -l < "$bad" | tr -d ' ') scenes"; exit 1; }; }

# The same picture without the colour that lives in the tiles alone (two draws of the window's corners use it): with it a joined pass has tiles of 64 x 32, without it 64 x 64. What the difference takes
# (PASS <texture> <level> <width> <height> <how it begins> <colours that the driver leaves out> <the texture that lives in the tiles>)
awk '$1 == "PASS" && $8 >= 0 { $7 = 1; $8 = -1 } $1 == "DRAW" && ($2 == "c" || $2 == "t") { $2 = "b" } { print }' "$V/work/window.txt" > "$V/work/window1.txt"
cmp -s "$V/work/window.txt" "$V/work/window1.txt" && { echo "once.sh: FAILED: the picture has no second colour"; exit 1; }
onecolour=("$V/work/recorded" "$V/work/recorded.metallib" "$V/work/window1.txt" 2)

# ---- the largest first
# (V3DSOFTCLOCK: the V3D in software takes seconds for a large picture, and by the clock the driver would join the passes of the two in different ways)
all=(V3DSOFTCLOCK=1000 V3DHIDDEN=0 "${one[@]}") hidden=(V3DSOFTCLOCK=1000 V3DHIDDEN=1 "${one[@]}") anyway=(V3DSOFTCLOCK=1000 V3DHIDDEN=2 "${one[@]}")
alike() { # <right|times> <scene> <scene with hidden draws>: the same jobs with the same draws, but for what is hidden
    local said; said="$(python3 -B tools/hiddenlists.py "$V/$1/jobs/$2" "$V/$1/jobs/$3")" || { echo "$3: FAILED: these are other jobs than those of $2: $said"; return 1; }
    echo "$3: ${said#hiddenlists: }" >&2 # (what the loop below says goes into a plan)
}
if [ "$about" = hidden ]; then
    start made times window-all -- "${all[@]}" -- "${draws[@]}"; start made times window-hidden -- "${hidden[@]}" -- "${draws[@]}"
    start made times window-one-colour-all -- "${all[@]}" -- "${onecolour[@]}"; start made times window-one-colour-hidden -- "${hidden[@]}" -- "${onecolour[@]}"
    read -r -a cases <<< "${CASES:-whole frame six title passes sampled fills second-beside half-over after-whole-0 after-frame-0 after-frame-1 after-frame-2 after-the-last half red}"
    for c in "${cases[@]}"; do
        start made right "$c-all" -- "${all[@]}" -- "$V/work/hidden" "$V/work/hidden.metallib" "$V/work/$c-all.out" cases "$c"
        start made right "$c-hidden" -- "${anyway[@]}" -- "$V/work/hidden" "$V/work/hidden.metallib" "$V/work/$c-hidden.out" cases "$c"
    done; over
    for w in window window-one-colour; do # (else the times say nothing about it)
        alike times "$w-all" "$w-hidden" || exit 1
        # four fills of 1,118 areas are hidden in each picture
        awk -v w="$w" '/^PICTURE/ { pictures++ } /^recorded:/ { less = $(NF - 4) } END { printf "%s: %d areas less in %d pictures\n", w, less, pictures; exit !(pictures > 0 && less >= 4000 * pictures) }' "$V/work/$w-hidden/said.txt" \
            || { echo "once.sh: FAILED: $w: that is less than its window has"; exit 1; }
    done
    for c in "${cases[@]}"; do
        cmp -s "$V/work/$c-all.out" "$V/work/$c-hidden.out" || { echo "$c: FAILED: the V3D in software draws something else without what is hidden"; exit 1; }
        alike right "$c-all" "$c-hidden" || exit 1
        ! grep -q ': 0 left out, 0 drawn around' "$V/work/$c-hidden/said.txt" || { echo "$c: FAILED: nothing is hidden"; exit 1; }
        echo "$c-all 1 whether all draws of $c are right"; echo "$c-hidden 1 whether it is right without what nobody sees"
    done > "$V/work/right.plan"
    { echo "window-all 5 how long a V3D takes for a picture of a large window, passes as one, with every draw"; echo "window-hidden 5 the same without the draws that a later one covers"
      echo "window-one-colour-all 5 as window-all, but no draw uses a colour that lives in the tiles alone: 64 x 64 instead of 64 x 32"; echo "window-one-colour-hidden 5 as window-hidden, likewise"
       # and at the end, as no V3D has run tiles that store nothing out of such jobs: what a picture's time goes to (parts.py)
       for w in window-all window-hidden; do for p in memoryless drawless neither; do
           python3 -B tools/visit/parts.py "$V/times/jobs/$w" "$V/times/jobs/$w-$p" $p >&2 || exit 1
           case $p in memoryless) said="its tiles neither loaded nor stored";; drawless) said="its tiles loaded and stored, and nothing drawn into them";; *) said="neither: sorting, and the way over the tiles";; esac
           echo "$w-$p 5 $w, $said"
       done; done; } > "$V/work/times.plan" || exit 1
else
start made times window-one-colour -- "${one[@]}" -- "${onecolour[@]}"; start made times window-one-colour-apart -- "${apart[@]}" -- "${onecolour[@]}"
start made times window-apart -- "${apart[@]}" -- "${draws[@]}"; start made times window-as-one -- "${one[@]}" -- "${draws[@]}"; start made times window-plain -- "${plain[@]}" -- "${draws[@]}"
read -r -a cases <<< "${CASES:-forty again chain twin half levels byprocessor beside secondlater nothing lastread laterkernel aliased}"
for c in "${cases[@]}"; do
    start made right "$c-apart" -- "${apart[@]}" -- "$V/work/once" "$V/work/once.metallib" "$V/work/$c-apart.out" cases "$c"
    start made right "$c-as-one" -- "${one[@]}" -- "$V/work/once" "$V/work/once.metallib" "$V/work/$c-as-one.out" cases "$c"
done; over
for w in window-as-one window-plain window-one-colour; do # (else a time says nothing about passes that are drawn as one)
    joined="$(grep -h '^recorded:' "$V/work/$w/said.txt" | awk '{ print $2 }')"; [ "${joined:-0}" -gt 0 ] || { echo "once.sh: FAILED: $w: nothing was drawn as one"; exit 1; }
done
for c in "${cases[@]}"; do
    cmp -s "$V/work/$c-apart.out" "$V/work/$c-as-one.out" || { echo "$c: FAILED: the V3D in software draws something else as one"; exit 1; }
    echo "$c-apart 1 whether the passes of $c are right each for itself"; echo "$c-as-one 1 whether they are right as one"
done > "$V/work/right.plan"
{ echo "window-apart 5 how long a V3D takes for a picture of a large window, each pass for itself"; echo "window-as-one 5 the same with all passes as one that can be"
  echo "window-plain 5 the same as the driver itself decides it"; echo "window-one-colour 5 as window-as-one, but no draw uses a colour that lives in the tiles alone: 64 x 64 instead of 64 x 32"
  echo "window-one-colour-apart 5 as window-apart, likewise"; } > "$V/work/times.plan"
fi
end="$(cat "$V/work"/*.end | sort -n | tail -1)"
for set in right times; do
    { echo "seconds 240"; printf 'bytes %x\n' $(((end + 0xfffff) & ~0xfffff)); echo "gpu 7.1.$V3DPATCH"; echo "from $V3DSOFTBASE"; cat "$V/work/$set.plan"; } > "$V/$set/plan.txt"
    cp tools/visit/visit-linux.py tools/visit/compare.py tools/gpu-linux.py "$V/$set/"
    while read -r name _; do start tried "$set" "$name"; done < "$V/work/$set.plan"
done; over
for set in right times; do echo "$set: $(find "$V/$set/jobs" -name 'job-*' | wc -l | tr -d ' ') jobs of $(wc -l < "$V/work/$set.plan" | tr -d ' ') scenes, $(du -sh "$V/$set" | cut -f1 | tr -d ' ')"; done
echo "once.sh: ok"
