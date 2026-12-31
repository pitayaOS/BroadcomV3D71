#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# notearly.sh <soft.dylib>: whether a commit could return while the GPU still draws, or the first reason why not (-[BroadcomV3D71CommandBuffer whyNotEarly:shows:]), as the recorder of BroadcomV3D71Pace.h tells it.
# tools/notearly.m commits, on the V3D in software, a command buffer for each reason and some that have none; tools/pacering.py reads what the plug-in told. Then the thread and the time of the command buffers that
# are no picture, how many go into one page, and memory that goes back while a picture is prepared (V3DSOFTFREES: each time takes so long).
#   notearly.sh planted <soft.dylib> [<words of a name>]    the plug-in with one mistake each, which this has to find: each reason that is not looked at, for one
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
if [ "${1:-}" = planted ]; then
    soft="${2:?the V3D in software}"; only="${3:-}"; work="$(mktemp -d "${TMPDIR:-/tmp}/planted.XXXXXX")"; trap 'rm -rf "$work"' EXIT; missed=0; mkdir "$work/objects" "$work/programs"
    export WORK="$work" SDK="$(xcrun --sdk macosx --show-sdk-path)"
    compiles() { # <source> <object>
        xcrun clang -isysroot "$SDK" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -IBroadcomV3D71MTLDriver/mesa -Icompiler -c -o "$2" "$1"
    }
    export -f compiles; ls BroadcomV3D71MTLDriver/*.m BroadcomV3D71MTLDriver/*.c | xargs -P 4 -I{} bash -c 'compiles "$1" "$WORK/objects/$(basename "$1").o"' _ {}
    plant() { # <name> <what is there> <what is there instead>
        case "$1" in *"$only"*) ;; *) return;; esac
        rm -rf "$work/v.bundle" "$work/changed"; cp -R build/BroadcomV3D71MTLDriver.bundle "$work/v.bundle"; cp -R "$work/objects" "$work/changed"
        local file; file="$(python3 -I - "$work" "$2" "$3" <<'EOF'
import sys
work, old, new = sys.argv[1:]; names = [name for name in ("CommandQueue.m", "Pace.m", "Memory.m") if open(f"BroadcomV3D71MTLDriver/BroadcomV3D71{name}").read().count(old) == 1]
if len(names) != 1: sys.exit(1)
open(f"{work}/BroadcomV3D71{names[0]}", "w").write(open(f"BroadcomV3D71MTLDriver/BroadcomV3D71{names[0]}").read().replace(old, new)); print(f"BroadcomV3D71{names[0]}")
EOF
)" || { echo "$1: FAILED: there is no such place any more"; missed=1; return; }
        compiles "$work/$file" "$work/changed/$file.o"
        xcrun clang -isysroot "$SDK" -mmacosx-version-min=26.5 -arch arm64 -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface -o "$work/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$work"/changed/*.o
        codesign -f -s - "$work/v.bundle" 2> /dev/null
        if V3DBUNDLE="$work/v.bundle" V3DCACHE="$work/programs" bash tools/notearly.sh "$soft" > "$work/said.txt" 2>&1; then echo "$1: FAILED: nobody saw it"; missed=1; else echo "$1: seen: $(grep -m 1 WRONG "$work/said.txt" | cut -c1-200)"; fi
    }
    # The reasons, in their order
    plant "several buffers at once" "if (count != 1) {" "if (count == 0) {"
    plant "a job that is no pass" "job.notEarly != 0 ? job.notEarly : kBroadcomV3D71NotDraws" "job.notEarly != 0 ? job.notEarly : kBroadcomV3D71NotEarlies"
    plant "a pass that does not only draw" "[job onlyDraws] ? kBroadcomV3D71NotEarlies : kBroadcomV3D71NotDraws" "kBroadcomV3D71NotEarlies"
    plant "something made late" "job.makesDrawsLate ? kBroadcomV3D71NotReady : " ""
    plant "a target that others look at" "why = MIN(why, kBroadcomV3D71NotOurs);" ""
    plant "a target over a buffer" "texture.buffer != nil || texture.memory.programs" "texture.memory.programs"
    plant "the size of the display's surface" " && pixelsOf(texture.iosurface) >= atomic_load_explicit(&gLargest, memory_order_relaxed)" ""
    plant "no surface of the display's" "why = shown ? why : MIN(why, kBroadcomV3D71NotShown);" ""
    plant "a buffer over a surface" "why = MIN(why, kBroadcomV3D71OverSurface);" ""
    plant "all memory of the program's counts as a surface's" " && [self othersSee:buffer.memory]" ""
    plant "something sampled in place" "why = MIN(why, kBroadcomV3D71InPlace);" ""
    plant "an old copy that notes missing tiles" "why = MIN(why, kBroadcomV3D71LacksTiles);" ""
    plant "an old copy that notes nothing counts" "texture.notesWhatItLacks && !shows" "!shows"
    plant "one that notes and is not old counts" " && !texture.copyIsCurrent" ""
    plant "the display's own other page counts" " && !shows(texture) && " " && "
    plant "a wait for an event" "    }];
    job.notEarly = kBroadcomV3D71HasEvent;" "    }];"
    plant "an event's signal" "    job.always = YES;
    job.notEarly = kBroadcomV3D71HasEvent;" "    job.always = YES;"
    plant "an event's signal when it is scheduled" "_atScheduling != nil ? kBroadcomV3D71HasEvent : " ""
    plant "a residency set" "self.hasResidencySets ? kBroadcomV3D71HasSet
        : " ""
    plant "a time before the pass" "        job.notEarly = kBroadcomV3D71HasSample;" ""
    plant "a time behind the last pass" "_ends != nil ? kBroadcomV3D71HasSample : " ""
    plant "of two reasons the last is told" "why = MIN(why, job.notEarly != 0 ? job.notEarly : kBroadcomV3D71NotDraws);" "why = job.notEarly != 0 ? job.notEarly : MIN(why, kBroadcomV3D71NotDraws);"
    # What else is told
    plant "a command buffer that is no picture is not told" "            gOthers[(o.number - 1) % kOthers] = o;" ""
    plant "whether one of them works with a display's surface" ".touches = touchesDisplay(jobs)" ".touches = NO"
    plant "who commits" ".thread = p.thread" ".thread = 0"
    plant "memory that goes back is not counted" "    BroadcomV3D71PaceGave(began);" ""
    plant "memory that goes back counts for all pictures after it" "        gCalls.first = gCalls.depth > 1 ? now : 0;
        gCalls.given = (struct Given){0};" "        gCalls.first = gCalls.depth > 1 ? now : 0;"
    plant "the longest is the sum" "MAX(gCalls.given.longest, took)" "gCalls.given.all"
    exit $missed
fi
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/notearly.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work"
cat > "$work/notearly.metal" <<'EOF'
#include <metal_stdlib>
using namespace metal;
vertex float4 corner(uint id [[vertex_id]]) { return float4(float(id & 1) * 4 - 1, float(id >> 1) * 4 - 1, 0, 1); }
vertex float4 placed(uint id [[vertex_id]], uint base [[base_vertex]], const device float4 *corners [[buffer(0)]]) { return corners[id - base]; }
fragment half4 colour() { return half4(0.25, 0.5, 0.75, 1); }
fragment half4 shows(float4 at [[position]], texture2d<half> picture [[texture(0)]]) { constexpr sampler linear(filter::linear); return picture.sample(linear, at.xy / 512); }
fragment half4 elements(float4 at [[position]], texture_buffer<half> from [[texture(0)]]) { return from.read(uint(at.x)); }
fragment half4 samples(float4 at [[position]], texture2d_ms<half> from [[texture(0)]]) { return from.read(uint2(at.xy) % 64, 1); }
kernel void fills(device uint *to [[buffer(0)]], uint at [[thread_position_in_grid]]) { to[at] = 0; }
EOF
xcrun metal -mmacosx-version-min=26.0 -o "$work/notearly.metallib" "$work/notearly.metal"
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -framework Foundation -framework Metal -framework IOSurface tools/notearly.m "$soft" -o "$work/notearly" 2>&1 \
    | { grep -v "built for newer" || true; }
export V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" V3DCACHE="${V3DCACHE:-}" V3DPERF=3 V3DLOG=1 V3DCOPIED=2 V3DSOFTFREES=3000 V3DPICTURE="$work/asked"
perl -e 'alarm 300; exec @ARGV' "$work/notearly" "$work/notearly.metallib" "$work/notes" > "$work/said" 2> "$work/log" || { echo "notearly: FAILED: WRONG: $(tail -1 "$work/said") $(tail -1 "$work/log")"; exit 1; }
python3 -I - "$work" "$root/tools/pacering.py" <<'EOF' || { echo "notearly: FAILED"; exit 1; }
import collections, csv, itertools, re, subprocess, sys
work, reader = sys.argv[1:]; wrong = 0
def check(name, good, what):
    global wrong
    if not good: wrong += 1; print(f"notearly: {name}: WRONG: {what}")
def table(name): return [{k: int(v) if v != "" else None for k, v in r.items()} for r in csv.DictReader(l for l in open(f"{work}/{name}") if not l.startswith("#"))]
r = subprocess.run([sys.executable, "-I", reader, f"{work}/log", f"out={work}/pictures", f"others={work}/others"], capture_output=True, text=True); said = r.stdout + r.stderr
if r.returncode != 0: print(f"notearly: WRONG: {said}"); sys.exit(1)
notes = [(l.split()[0], *map(int, l.split()[1:])) for l in open(f"{work}/notes")]; NAME = "not_early_by_name_and_size"
ours, theirs = [n for n in notes if n[2] != 0], [n for n in notes if n[2] == 0]; pictures, others = table("pictures"), table("others")
check("all", (len(pictures), len(others)) == (len(ours), len(theirs)), f"{len(pictures)} pictures of {len(ours)}, {len(others)} other commits of {len(theirs)}")
for p, (name, reason, surface, _, thread, given) in zip(pictures, ours):
    check(name, p[NAME] == reason, f"reason {p[NAME]}, not {reason}")
    check(name, (p["surface"], p["thread"]) == (surface, thread), f"surface {p['surface']}, thread {p['thread']}, not {surface} and {thread}")
    if given >= 0: check(name, p["given_back"] == given and p["given_back_us"] >= 3000 * given and p["given_back_longest_us"] >= 3000 * (given > 0) and (given < 2 or p["given_back_longest_us"] < p["given_back_us"]),
                         f"memory went back {p['given_back']} times, {p['given_back_us']} us, the longest {p['given_back_longest_us']}: not {given} times 3000 or more")
for o, (name, reason, _, touches, thread, _) in zip(others, theirs):
    check(name, o[NAME] == reason, f"reason {o[NAME]}, not {reason}")
    check(name, (o["touches_display"], o["thread"]) == (touches, thread), f"touches {o['touches_display']}, thread {o['thread']}, not {touches} and {thread}")
check("all", set(range(12)) <= {n[1] for n in notes}, "a reason has no case")
# Each other commit lies where it was between the pictures
order = sorted([(p["committed"], i) for i, p in zip((i for i, n in enumerate(notes) if n[2] != 0), pictures)] + [(o["committed"], i) for i, o in zip((i for i, n in enumerate(notes) if n[2] == 0), others)])
check("all", [i for _, i in order] == list(range(len(notes))) or order[0][0] < 2**30 < order[-1][0], "the times of the commits are not in their order")
check("all", all(o["returned"] is not None and o["returned"] != o["committed"] for o in others), "a commit without its return")
pages = collections.Counter([len(list(g)) for _, g in itertools.groupby(n[2] for n in ours)][1:-1]); expected = ", ".join(f"{n} in {times} pages" for n, times in sorted(pages.items()))
check("pages", f"before another is drawn into: {expected}\n" in said, f"not \"{expected}\":\n{said}")
early = sum(n[1] == 0 for n in ours); check("reader", re.search(rf"(?m)^  it could +{early} +{100 * early / len(ours):.1f} %$", said), said)
check("reader", f"{len(theirs)} other commits; {sum(n[3] for n in theirs)} work with" in said, said)
sys.exit(wrong != 0)
EOF
echo "notearly: ok: each reason, some that have none, the commits that are no picture with their thread, how many go into a page, and memory that goes back"
