#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# patchscenes.sh [<folder>]: the scenes of draws of patches (tools/scenes.m, tessellationScenes) drawn by this Mac's GPU in two ways, by Metal's tessellation and by the
# stand-in: our own dividing (BroadcomV3D71MTLDriver/BroadcomV3D71Tessellation.c) with the draws of instances that the driver makes of it. The pictures have to be the
# same, as tools/linux-gpu.sh compares them. Then the stand-in once more for each mistake that a driver could make: the scenes named beside it have to notice
# it, both that of quads and that of triangles, and every scene has to be named somewhere. And DICE (600) draws by chance in both ways, of the seeds 1 to 3: there a
# few pixels may be others, of lines and at the edge of a sliver. Needs tools/build-plugin.sh and no Pi; ten seconds.
set -euo pipefail; cd "$(dirname "$0")/.."
work="${1:-$(mktemp -d "${TMPDIR:-/tmp}/patchscenes.XXXXXX")}"; [ $# != 0 ] || trap 'rm -rf "$work"' EXIT
mistakes=( # its name in tools/scenes.m, and who has to notice it
    "partition: pow2 whole odd even terrain16 terrain32"
    "largest: limit limitodd terrain16"
    "factors by patch: constant byinstance byboth listindex indirectboth layers viewports between"
    "factors by instance: pow2 whole odd even instances index16 byboth"
    "one set of factors: instances part list byboth byinstance"
    "factors' offset: pow2 constant byinstance"
    "stride of factors: byinstance byboth listindex indirectboth layers viewports between"
    "base instance: byinstance byboth listindex indirectboth layers viewports between"
    "scale: scale scales curved"
    "scale not set: scales"
    "list: list listindex indirectboth numbers between parts"
    "list offset: list listindex indirectboth numbers between parts"
    "first patch: byboth part list index32 listindex indirect indirectboth numbers scales"
    "one instance: constant byinstance byboth instances rate listindex indirect indirectboth strides numbers memory layers viewports between parts"
    "indirect: indirect indirectboth"
    "indices: index16 index32 listindex indirectboth between"
    "indices' size: index16 index32 listindex indirectboth between"
    "indices' offset: index16 index32 listindex indirectboth between"
    "winding: turned"
    "lines: lines"
    "culling: culled turned"
    "primitive_id: numbers"
    "instance_id: numbers memory layers viewports"
    "base_instance: numbers"
    "rate: rate"
    "step of patches' data: sametint"
    "stride of points: strides"
    "stride of patches' data: strides"
    "stride of instances' data: strides"
    "order of a colour: formats"
    "points of the draw: morepoints saidpoints"
    "points of the function: saidpoints anypoints"
    "points beyond the fourth: curved"
    "layer: layers"
    "viewport: viewports"
    "the last draw: between"
    "the second part: parts"
    "pattern: pow2 whole odd even limit limitodd byinstance byboth instances rate scale part list index16 index32 indirect culled turned formats scales between"
    "base record: pow2 whole odd even limit byboth instances part list index16 index32 indirect numbers formats memory between parts"
)
draw() { # <folder> [<name>=<value>...]
    rm -rf "$1"; mkdir -p "$1"
    env SCENES=tessellation "${@:2}" build/scenes --system "$1" > "$1.txt" || { echo "patchscenes.sh: FAILED: $(grep -m 1 FAILED "$1.txt")"; return 1; }
}
draw "$work/metal" DIVIDED=0 & first=$!
draw "$work/divided" DIVIDED=1; wait "$first"
diced=()
for seed in 1 2 3; do
    dice=(SCENES=dicedpatches PATCHDICE="$seed,$((${DICE:-600} / 3))")
    { draw "$work/diced-$seed-metal" "${dice[@]}" DIVIDED=0 && draw "$work/diced-$seed-divided" "${dice[@]}" DIVIDED=1; } & diced+=($!)
done
for one in "${diced[@]}"; do wait "$one"; done
printf '%s\n' "${mistakes[@]}" > "$work/mistakes.txt"
drawing=()
for i in "${!mistakes[@]}"; do
    draw "$work/mistake-$i" DIVIDED=1 PATCHFAULT="${mistakes[$i]%%:*}" & drawing+=($!)
    if [ $((i % 3)) = 2 ]; then for one in "${drawing[@]}"; do wait "$one"; done; drawing=(); fi
done
for one in ${drawing[@]+"${drawing[@]}"}; do wait "$one"; done
python3 -I - "$work" <<'END'
import array, os, sys
work = sys.argv[1]; failed = 0
scenes = open(work + "/metal/scenes.txt").read().split()
pictures = {s: sorted(f for f in os.listdir(work + "/metal") if f.startswith(s + ".") and f.endswith(".raw")) for s in scenes}
SIDE = 128
def read(folder, name): return open("%s/%s/%s" % (work, folder, name), "rb").read()
def apart(name, x, y, most): # how many pixels are further apart than tools/linux-gpu.sh allows, and how many are not the same; not more than `most` of the first
    far = other = 0
    if x == y: return 0, 0
    for row in range(0, len(x), 4 * SIDE):
        a, b = x[row:row + 4 * SIDE], y[row:row + 4 * SIDE]
        if a == b: continue
        if ".depth" in name: gaps = [abs(p - q) for p, q in zip(array.array("f", a), array.array("f", b))]; far += sum(not g <= 0.0003 for g in gaps)
        else: gaps = [max(abs(a[i + c] - b[i + c]) for c in range(4)) for i in range(0, len(a), 4)]; far += sum(g > 1 for g in gaps)
        other += sum(g != 0 for g in gaps)
        if far > most: break
    return far, other
drawn = {}
for s in scenes:
    counts = []; said = []
    for f in pictures[s]:
        x, y = read("metal", f), read("divided", f)
        if ".depth" in f: counts.append(sum(z != 1 for z in array.array("f", x)))
        far, other = apart(f, x, y, 1 << 30)
        said.append("%s %d" % (f[len(s) + 1:-4], other))
        if far: failed += 1; print("%s FAILED: %s: %d pixels of the stand-in are others than Metal's" % (s, f, far))
    drawn[s] = min(counts)
    if drawn[s] < 500: failed += 1; print("%s FAILED: only %d pixels are drawn: it shows nothing" % (s, drawn[s]))
    print("%-16s %5d pixels drawn; not the same, but near enough: %s" % (s, drawn[s], ", ".join(said)))
empty = many = slight = 0
for seed in "123":
    for s in open("%s/diced-%s-metal/scenes.txt" % (work, seed)).read().split():
        many += 1; far = 0
        for f in (s + ".colour0.raw", s + ".depth.raw"):
            x = read("diced-%s-metal" % seed, f); far = max(far, apart(f, x, read("diced-%s-divided" % seed, f), 1 << 30)[0])
        empty += all(z == 1 for z in array.array("f", x)); slight += 0 < far <= 8
        if far > 8: failed += 1; print("%s FAILED: %d pixels of the stand-in are others than Metal's" % (s, far))
print("%d draws by chance, of which %d draw nothing; of %d others 1 to 8 pixels are not the same" % (many, empty, slight))
named = set()
for i, line in enumerate(open(work + "/mistakes.txt")):
    mistake, wanted = line.strip().split(": "); found = []
    for s in scenes:
        if any(apart(f, read("metal", f), read("mistake-%d" % i, f), 20)[0] > 20 for f in pictures[s]): found.append(s)
    for w in wanted.split():
        for s in ("quad" + w, "tri" + w):
            named.add(s)
            if s not in scenes: failed += 1; print("FAILED: there is no scene %s" % s)
            elif s not in found: failed += 1; print("FAILED: %s does not notice: %s" % (s, mistake))
    print("%s: noticed by %d of %d scenes" % (mistake, len(found), len(scenes)))
for s in scenes:
    if s not in named: failed += 1; print("FAILED: %s is not named beside any mistake" % s)
print("patchscenes.sh: %s" % ("%d scenes and %d draws by chance as Metal draws them, and every mistake noticed" % (len(scenes), many) if not failed else "%d FAILED" % failed))
sys.exit(failed != 0)
END
