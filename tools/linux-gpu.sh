#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# linux-gpu.sh [scenes|<folder of job files>]: the plug-in's jobs on a Pi 5's GPU under Linux, and what they drew compared with
# this Mac's GPU. No macOS boot: the Pi stays in its Linux, and nothing there is changed but the folder ~/broadcomv3d71.
#
#   tools/linux-gpu.sh            the scenes of tools/scenes.m: references drawn here, the jobs made with V3DBASE where Linux puts
#                                 the buffer, run there, every stored picture compared
#   tools/linux-gpu.sh scenes targets more   only these groups of them: passes, textures, more, targets, early, shapes, stages, layers, pipelines, resolves, corners, compute, stores,
#                                 arguments, samples, two, pairs, patches, tessellation, shared, stencils, and planes: colours of ten bits, not in "scenes"
#   DIVIDED=1 tools/linux-gpu.sh scenes tessellation   draws of patches by the stand-in of tools/scenes.m, with ordinary draws and not the driver's own for patches: what
#                                 differs here is the GPU's or the dividing's, what differs only without DIVIDED is the driver's
#   SIZE=0x18000000 tools/linux-gpu.sh scenes wide   pictures of up to 7680 pixels a side, and 16384 to sample, which do not fit the usual buffer and are not in "scenes"
#   tools/linux-gpu.sh scenes floats   32-bit floats by samplers that mix pixels, which the driver's functions do and not the GPU; not in "scenes"
#   REFERENCE=<folder of this Mac's pictures of that group> tools/linux-gpu.sh scenes floats   nothing is drawn on this Mac, and the scenes with private
#                                 settings of samplers are there too, which can hang a Mac's GPU (V3DPRIVATE=1 draws them: only on a Mac that nobody works at)
#   tools/linux-gpu.sh <folder>   job files made elsewhere (with V3DBASE): only run, the pictures copied back beside them
#
# PI=<user@address> has to be set: a Pi 5 under Linux, which ssh gets into without a question (tools/pi.sh). Needs tools/build-plugin.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
. tools/pi.sh
SIZE="${SIZE:-0x8000000}" # 128 MiB: one buffer for all of a job's memory
# one connection for all of it, which stays a minute for the next run
shared=(-o BatchMode=yes -o ControlMaster=auto -o ControlPersist=60 -o "ControlPath=/tmp/v3d71-%C")
work="$(mktemp -d "${TMPDIR:-/tmp}/linux-gpu.XXXXXX")"
remote=broadcomv3d71
# no patterns: the Pi's own shell may be zsh, for which one that matches nothing is an error
run_jobs() { # <folder of job files>: run on the Pi, one after the other; the pictures come back beside the jobs
    # packed: a job is megabytes of numbers as text, and most of them zeros
    { (cd "$1" && find . -maxdepth 1 \( -name 'job-*.txt' -o -name 'compute-*.txt' \) -print0 | COPYFILE_DISABLE=1 tar --no-xattrs --null -T - -cf - | gzip -1) \
        | ssh "${shared[@]}" "$PI" "rm -rf $remote/jobs && mkdir -p $remote/jobs && tar -xzf - -C $remote/jobs"; }
    ssh "${shared[@]}" "$PI" "cd $remote && GPULINUXDEBUG=${GPULINUXDEBUG:-} GPULINUXWHOLE=${GPULINUXWHOLE:-} python3 gpu-linux.py run $SIZE jobs/*.txt" | tee "$work/run.txt"
    ssh "${shared[@]}" "$PI" "cd $remote/jobs && find . -maxdepth 1 -name '*.raw' -print0 | tar --null -T - -cf - | gzip -1" | tar -xzf - -C "$1"
}

ssh "${shared[@]}" "$PI" "mkdir -p $remote"
scp "${shared[@]}" -q tools/gpu-linux.py "$PI:$remote/gpu-linux.py"
base="$(ssh "${shared[@]}" "$PI" "python3 $remote/gpu-linux.py base $SIZE")"
patch="$(ssh "${shared[@]}" "$PI" "python3 $remote/gpu-linux.py patch")"
echo "linux-gpu: V3D 7.1.$patch; Linux puts the buffer at $base"

if [ "${1:-scenes}" != scenes ]; then
    run_jobs "$1"
    echo "linux-gpu: files in $work"
    exit
fi
groups=(passes textures more targets early shapes stages layers pipelines resolves corners compute stores arguments samples two pairs patches tessellation shared stencils)
if [ $# -gt 1 ]; then groups=("${@:2}"); fi
if [ -n "${REFERENCE:-}" ]; then
    [ ${#groups[@]} = 1 ] || { echo "linux-gpu: REFERENCE is for one group"; exit 2; }
    export V3DPRIVATE=1
fi
# here, all groups at once: this Mac's own pictures, and the jobs
makers=()
for group in "${groups[@]}"; do
    mkdir -p "$work/$group/reference" "$work/$group/jobs"
    if [ -n "${REFERENCE:-}" ]; then
        cp -R "$REFERENCE/." "$work/$group/reference/"
    else
        SCENES="$group" build/scenes --system "$work/$group/reference" > "$work/$group/reference.txt" &
        makers+=($!)
    fi
    { SCENES="$group" V3DCACHE="${V3DCACHE:-}" V3DBASE="$base" V3DPATCH="$patch" build/scenes build/BroadcomV3D71MTLDriver.bundle "$work/$group/jobs" \
        > "$work/$group/jobs.txt" 2>&1 || true; } &
    makers+=($!)
done
for maker in "${makers[@]}"; do wait "$maker"; done
cat > "$work/compare.py" <<'EOF'
import math, os, struct, subprocess, sys
work = sys.argv[1]
lines = open(os.path.join(work, "reference", "scenes.txt")).read().splitlines()
failed = 0
# a job for each scene, or what is compared is another scene's: a program that was refused has none
for kind, first, wanted in (("compute", "compute-", sum(l.startswith("compute ") for l in lines)), ("render", "job-", sum(not l.startswith("compute ") for l in lines))):
    made = sum(f.startswith(first) and f.endswith(".txt") and "-layer" not in f for f in os.listdir(os.path.join(work, "jobs")))
    if made < wanted:
        print("%s FAILED: %d jobs for %d scenes: jobs.txt with V3DLOG=1 says which was left out" % (kind, made, wanted)); sys.exit(1)
renders = computes = 0
took = {l.split(":")[0]: float(l.split("done in ")[1].split()[0]) for l in open(sys.argv[2]) if "done in " in l}
for line in lines:
    if line.startswith("compute "):
        name = line[8:]
        job = os.path.join(work, "jobs", "compute-%03d.txt" % computes)
        computes += 1
        # loops that must end by themselves, and end here after many turns if they do not: that takes far longer
        us = took.get(os.path.basename(job), 0)
        if name.startswith("ends") and us > 10000:
            print("%-12s %-10s FAILED: took %.0f us, a loop did not end by itself" % (name, "time", us)); failed += 1
        for ref in sorted(f for f in os.listdir(os.path.join(work, "reference")) if f.startswith(name + ".") and f.endswith(".raw")):
            part = ref[len(name) + 1:-4]
            ours = "%s.%s.raw" % (job, part)
            expected = open(os.path.join(work, "reference", ref), "rb").read()
            if not os.path.exists(ours) and part.startswith("buffer") and os.path.exists(job) \
                    and ("stored %s " % part) not in open(job).read():
                print("%-12s %-10s only read" % (name, part)); continue
            if not os.path.exists(ours):
                print("%-12s %-10s FAILED: not computed" % (name, part)); failed += 1; continue
            got = open(ours, "rb").read()
            tree = os.path.join(work, "reference", ref + ".tree")
            if os.path.exists(tree):
                # a texture of any size, with all its levels and slices ("line": a buffer's elements, as they are)
                got = got if open(tree).read() == "line" else subprocess.run(["build/untile", ours, tree], capture_output=True).stdout
            elif part.startswith("image"):
                # a texture that a kernel wrote, in the GPU's own order (UIF without XOR; 4 bytes a pixel, square): line by line
                side = int((len(expected) // 4) ** 0.5)
                blocks_high = (side + 7) // 8
                lines = bytearray(len(expected))
                for y in range(side):
                    for x in range(side):
                        ux, uy = x // 4, y // 4
                        bx, by = ux // 2, uy // 2
                        block = (bx // 4) * blocks_high * 4 + bx % 4 + by * 4
                        at = 256 * block + (uy & 1) * 128 + (ux & 1) * 64 + (y % 4) * 16 + (x % 4) * 4
                        lines[4 * (y * side + x):4 * (y * side + x) + 4] = got[at:at + 4]
                got = bytes(lines)
            got = got[:len(expected)]
            if name.startswith("fetchfloats"): # numbers from 0 to 1 made of integers: the last bit of a float is open
                near = lambda a, b: a == b or abs(a - b) <= 2e-7 * max(abs(a), abs(b))
                got = b"".join(e if near(*struct.unpack("<ff", g + e)) else g
                               for g, e in ((got[i:i + 4], expected[i:i + 4]) for i in range(0, len(expected), 4)))
            wrong = [i for i in range(0, len(expected), 4) if max(abs(a - b) for a, b in zip(got[i:i + 4], expected[i:i + 4])) > (1 if part.startswith("image") else 0)]
            detail = "" if not wrong else "; first word %d: %s, not %s" % (wrong[0] // 4, got[wrong[0]:wrong[0] + 4].hex(), expected[wrong[0]:wrong[0] + 4].hex())
            print("%-12s %-10s %s%d of %d words differ%s" % (name, part, "FAILED: " if wrong else "", len(wrong), len(expected) // 4, detail))
            failed += len(wrong) != 0
        continue
    name = line
    n = renders
    renders += 1
    job = os.path.join(work, "jobs", "job-%03d.txt" % n)
    for ref in sorted(f for f in os.listdir(os.path.join(work, "reference")) if f.startswith(name + ".") and f.endswith(".raw")):
        picture = ref[len(name) + 1:-4]
        ours = "%s.%s.raw" % (job, picture)
        if "@" in picture: # of a pass of several layers, each drawn by a job of its own
            kind_of, layer = picture.split("@")
            ours = "%s.%s.raw" % (job if layer == "0" else job[:-4] + "-layer%s.txt" % layer, kind_of)
        by_hand = "mixed" if picture.startswith("mixed") else picture if picture in ("nearest", "farthest") else None
        if by_hand is not None:
            ours = "%s.%s.raw" % (job, "colour" + picture[5:] if by_hand == "mixed" else "depth")
        expected = open(os.path.join(work, "reference", ref), "rb").read()
        if not os.path.exists(ours):
            print("%-12s %-10s FAILED: not drawn" % (name, picture)); failed += 1; continue
        got = open(ours, "rb").read()
        if picture == "image100": # 8 x 8 of 16 bytes that a draw's vertex function wrote, in the GPU's own order: tiles of 2 x 2, blocks of 2 x 2 tiles
            line = b"".join(got[at:at + 16] for at in (256 * (y // 4 * 2 + x // 4) + (y // 2 & 1) * 128 + (x // 2 & 1) * 64 + (y & 1) * 32 + (x & 1) * 16 for y in range(8) for x in range(8)))
            wrong = sum(line[i:i + 16] != expected[i:i + 16] for i in range(0, 1024, 16)) if len(expected) == 1024 else 64
            print("%-12s %-10s %s%d of 64 pixels differ" % (name, picture, "FAILED: " if wrong else "", wrong)); failed += wrong != 0
            continue
        if by_hand is not None:
            # the four samples of each pixel, 2 x 2 of them, in the GPU's own order of blocks: what the CPU makes of them after the pass
            cpp = len(expected) // 4096
            letter = open(os.path.join(work, "reference", ref + ".numbers")).read()[0]
            shared = open(os.path.join(work, "reference", ref + ".numbers")).read().startswith("shared")
            if shared: letter = "I"
            part = struct.calcsize(letter)
            across = 8 if cpp <= 2 else 4 if cpp <= 8 else 2
            down = 64 // cpp // across
            rows = 128 // (2 * down)
            def sample(x, y):
                bx, by = x // across // 2, y // down // 2
                at = 256 * (bx // 4 * 4 * rows + bx % 4 + by * 4) + (y // down & 1) * 128 + (x // across & 1) * 64 + (y % down * across + x % across) * cpp
                return struct.unpack_from("<%d%s" % (cpp // part, letter), got, at)
            made = []
            def shared_mean(words): # as kMixesShared in BroadcomV3D71RenderPass.m: the mean through halves, half a step up
                def half(v): # the nearest, and of two as near the greater
                    step = 2.0 ** (max(math.frexp(v)[1], -13) - 11)
                    return math.floor(v / step + 0.5) * step
                mean = [half(sum((w >> 9 * c & 511) * 2.0 ** ((w >> 27) - 24) for w in words) / 4) for c in range(3)]
                top = max(mean)
                e = max(math.frexp(top)[1] + 15, 0) if top > 0 else 0
                if math.floor(top * 2.0 ** (24 - e) + 0.5) == 512: e += 1
                return sum(int(math.floor(v * 2.0 ** (24 - e) + 0.5)) << 9 * c for c, v in enumerate(mean)) | e << 27
            for y in range(64):
                for x in range(64):
                    four = list(zip(sample(2 * x, 2 * y), sample(2 * x + 1, 2 * y), sample(2 * x, 2 * y + 1), sample(2 * x + 1, 2 * y + 1)))
                    made += [shared_mean(four[0])] if shared else [min(c) if by_hand == "nearest" else max(c) if by_hand == "farthest" else sum(c) / 4 if letter == "f" else (sum(c) + 2) >> 2 for c in four]
            got = struct.pack("<%d%s" % (len(made), letter), *made)
        tree = os.path.join(work, "reference", ref + ".tree")
        if os.path.exists(tree):
            got = got if open(tree).read() == "line" else subprocess.run(["build/untile", ours, tree], capture_output=True).stdout
        elif picture.startswith("image"):
            # a texture that a fragment function wrote, in its copy in the GPU's own order (UIF without XOR, 4 bytes a pixel,
            # square), as a kernel's: line by line
            side = int((len(expected) // 4) ** 0.5)
            blocks_high = (side + 7) // 8
            lines = bytearray(len(expected))
            for y in range(side):
                for x in range(side):
                    ux, uy = x // 4, y // 4
                    bx, by = ux // 2, uy // 2
                    block = (bx // 4) * blocks_high * 4 + bx % 4 + by * 4
                    at = 256 * block + (uy & 1) * 128 + (ux & 1) * 64 + (y % 4) * 16 + (x % 4) * 4
                    lines[4 * (y * side + x):4 * (y * side + x) + 4] = got[at:at + 4]
            got = bytes(lines)
        got = got[:len(expected)]
        # a blend between two levels: V3D works out how far between them with fewer bits than Apple's GPUs, up to 3 apart in 255;
        # with a bias the level comes from the picture's slopes, which adds one
        allowed = 2 if name in ("dual4", "most8", "centroid4", "centroidturns4") else 4 if name.startswith("bias") else 3 if name.startswith(("mix", "lodclamp")) else 1
        kind = os.path.join(work, "reference", ref + ".numbers")
        if os.path.exists(kind):
            # numbers of another kind (tools/scenes.m, kKinds): channel by channel
            import struct as numbers
            form, apart, *side = open(kind).read().split()
            side = int(side[0]) if side else 64 # pixels in a row
            def small(bits, value):
                e, m = value >> bits, value & ((1 << bits) - 1)
                return m / (1 << bits) * 2 ** -14 if e == 0 else (1 + m / (1 << bits)) * 2.0 ** (e - 15)
            def channels(data):
                if form == "shared": # and the step last
                    return [[(w >> 9 * c & 511) * 2.0 ** ((w >> 27) - 24) for c in range(3)] + [2.0 ** ((w >> 27) - 24)] for w in numbers.unpack("<%dI" % (len(data) // 4), data)]
                if form == "small":
                    return [[small(6, w & 0x7ff), small(6, w >> 11 & 0x7ff), small(5, w >> 22)] for w in numbers.unpack("<%dI" % (len(data) // 4), data)]
                if ":" not in form:
                    return [[v] for v in numbers.unpack("<%d%s" % (len(data) // numbers.calcsize(form), form), data)]
                widths = [int(w) for w in form.split(":")]
                size = sum(widths) // 8
                out = []
                for word in numbers.unpack("<%d%s" % (len(data) // size, "H" if size == 2 else "I"), data):
                    out.append([])
                    for w in widths:
                        out[-1].append(word & ((1 << w) - 1)); word >>= w
                return out
            e, g = channels(expected), channels(got.ljust(len(expected), b"\0"))
            per = max(1, len(e) // (side * side)) # numbers of a pixel, or 1
            most, far = 0, []
            for k in range(len(e)):
                d = max(abs(a - b) for a, b in zip(e[k][:3], g[k])) / max(e[k][3], g[k][3]) if form == "shared" else max(abs(a - b) if a == a and b == b else (0 if a != a and b != b else 9e9) for a, b in zip(e[k], g[k]))
                most = max(most, d)
                if d > float(apart): far.append(k // per)
            wrong = len(set(far))
            detail = "" if not far else "; first at (%d, %d): %s, not %s" % (far[0] % side, far[0] // side, g[per * far[0]:per * far[0] + per], e[per * far[0]:per * far[0] + per])
            print("%-16s %-10s %s%d of %d pixels differ by more than %s, at most %s%s" % (name, picture, "FAILED: " if wrong else "", wrong, len(e) // per, apart, ("%.6f" % most).rstrip("0").rstrip("."), detail))
            failed += wrong != 0
            continue
        if len(expected) == 8 * 64 * 64:
            # 16-bit floats: as numbers, 1/512 apart at most
            import struct as halves
            e, g = halves.unpack("<%de" % (len(expected) // 2), expected), halves.unpack("<%de" % (len(got) // 2), got.ljust(len(expected), b"\0"))
            apart = 1 / 128 if name == "most16f" else 1 / 512 # up to 4 there, not 1
            far = [k // 4 for k in range(len(e)) if abs(e[k] - g[k]) > apart or (e[k] != e[k]) != (g[k] != g[k])]
            detail = "" if not far else "; first at (%d, %d): %s, not %s" % (far[0] % 64, far[0] // 64, g[4 * far[0]:4 * far[0] + 4], e[4 * far[0]:4 * far[0] + 4])
            wrong = len(set(far))
            print("%-12s %-10s %s%d of %d pixels differ by more than 1/512%s" % (name, picture, "FAILED: " if wrong else "", wrong, 4096, detail))
            failed += wrong != 0
            continue
        if got == expected: # millions of pixels, in the group wide
            print("%-12s %-10s 0 of %d pixels differ" % (name, picture, len(expected) // 4)); continue
        wrong = sum(1 for i in range(0, len(expected), 4) if max(abs(a - b) for a, b in zip(expected[i:i + 4], got[i:i + 4])) > allowed)
        first = next((i // 4 for i in range(0, len(expected), 4) if max(abs(a - b) for a, b in zip(expected[i:i + 4], got[i:i + 4])) > allowed), None)
        side = math.isqrt(len(expected) // 4) # of a square picture, as most are
        detail = "" if first is None else "; first at (%d, %d): %s, not %s" % (first % side, first // side, got[4 * first:4 * first + 4].hex(), expected[4 * first:4 * first + 4].hex())
        print("%-12s %-10s %s%d of %d pixels differ by more than %d%s" % (name, picture, "FAILED: " if wrong else "", wrong, len(expected) // 4, allowed, detail))
        failed += wrong != 0
# A pass smaller than its texture: where the copy that the GPU stored is not as the picture. Only beyond the pass, and not past the
# tile that it ends in, may it differ: that much the plug-in makes anew (edgesOf in BroadcomV3D71RenderPass.m).
import re
said = open(os.path.join(sys.argv[1], "..", "run.txt")).read()
drawn = [l for l in open(os.path.join(work, "reference", "scenes.txt")).read().splitlines() if not l.startswith("compute ")]
for k, (width, height) in enumerate(((97, 98), (320, 200), (131, 64), (33, 21))):
    for step in (2, 4):
        name = "larger%d-%d" % (k, step)
        if name not in drawn: continue
        line = re.search(r"job-%03d\.txt: (.*)" % drawn.index(name), said)
        line = line.group(1) if line else "no such job"
        seen = re.search(r"(\d+) of them within (\d+) x (\d+), none beyond (\d+) x (\d+)", line)
        good = "own copy" in line and "is right" in line
        if seen:
            inside, right, bottom, far, low = map(int, seen.groups())
            good = inside == 0 and right >= width and bottom >= height and far <= (width + 63) // 64 * 64 and low <= (height + 31) // 32 * 32
        print("%-12s %-10s %s%s" % (name, "GPU's copy", "" if good else "FAILED: ", line.split("; the GPU's own copy ")[-1]))
        failed += not good
print("linux-gpu: %s" % ("all pictures as this Mac's GPU draws them" if failed == 0 else "%d pictures FAILED" % failed))
sys.exit(failed != 0)
EOF
# and there one group after the other: it is one GPU
failed=0
for group in "${groups[@]}"; do
    run_jobs "$work/$group/jobs"
    if [ "$group" = planes ]; then # colours of ten bits, by the exact numbers
        [ -x build/qpu-run ] || bash tools/qpu-run.sh > /dev/null
        python3 tools/planes.py "$work/$group/jobs" "$work/$group/reference" --drawn -v || failed=1
        continue
    fi
    python3 -I "$work/compare.py" "$work/$group" "$work/run.txt" || failed=1
done
echo "linux-gpu: files in $work"
exit $failed
