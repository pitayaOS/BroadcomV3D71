#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# pacering.sh <soft.dylib>: whether the ring in memory (BroadcomV3D71Pace.h) has the times of a picture in the right columns. tools/pacering.m draws pictures with known waits on the V3D in software and notes the
# time around each of its calls; tools/pacering.py reads what the plug-in told. Then: 700 pictures, of which the last 512 stay; two threads; stopped twice, begun at once again, ended by the time; nothing
# told without the switch; what lies between the jobs by its parts, with a known wait inside of each of the plug-in's methods that a part is made of (V3DPERF=3, and 1 for what that measures itself), jobs whose time the kext does not know, rows that are brought back out of a copy, and what v3dperf is by the boot arguments and V3DPERF; pictures that overlap, fail, are never committed, are committed in another's handler, by a thread that comes after the one that made them, or are let go of too early; passes drawn as
# one; and the reader with a display's record and a clock that runs over, both made up, and with lines that are spoiled.
#   pacering.sh planted <soft.dylib> [<words of a name>]    the plug-in with one mistake each, which this has to find (about a minute for each)
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
if [ "${1:-}" = planted ]; then
    soft="${2:?the V3D in software}"; only="${3:-}"; work="$(mktemp -d "${TMPDIR:-/tmp}/planted.XXXXXX")"; trap 'rm -rf "$work"' EXIT; missed=0
    plant() { # <name> <what is there> <what is there instead> [<what is there, in the same file> <what is there instead>...]
        case "$1" in *"$only"*) ;; *) return;; esac
        rm -rf "$work/source" "$work/v.bundle"; cp -R BroadcomV3D71MTLDriver "$work/source"; cp -R build/BroadcomV3D71MTLDriver.bundle "$work/v.bundle"
        python3 -I - "$work/source" "${@:2}" <<'EOF' || { echo "$1: FAILED: there is no such place any more"; missed=1; return; }
import sys
folder, *places = sys.argv[1:]; paths = [f"{folder}/BroadcomV3D71{name}" for name in ("Pace.m", "CommandQueue.m", "Texture.m", "Told.m", "RenderPass.m")]; found = [path for path in paths if open(path).read().count(places[0]) == 1]
if len(found) != 1: sys.exit(1)
text = open(found[0]).read()
for old, new in zip(places[::2], places[1::2], strict=True):
    if text.count(old) != 1: sys.exit(1)
    text = text.replace(old, new)
open(found[0], "w").write(text)
EOF
        xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface \
            -IBroadcomV3D71 -I"$work/source/mesa" -Icompiler -o "$work/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$work"/source/*.m "$work"/source/*.c
        codesign -f -s - "$work/v.bundle" 2> /dev/null
        if V3DBUNDLE="$work/v.bundle" bash tools/pacering.sh "$soft" > "$work/said.txt" 2>&1; then echo "$1: FAILED: nobody saw it"; missed=1; else echo "$1: seen: $(grep -m 1 WRONG "$work/said.txt" | cut -c1-200)"; fi
    }
    plant "a call inside of another counts again" "if (--gCalls.depth == 0) {" "if (gCalls.depth-- != 0) {"
    plant "the first job is the last" "pace->jobs++ == 0 ? asked" "pace->jobs++ < 1000 ? asked"
    plant "calls go on counting after a picture" "gCalls.mark = sumAt(now);" ""
    plant "the first 512 stay" "        gRing[(p.number - 1) % kPictures] = p;" "        if (p.number <= kPictures) gRing[p.number - 1] = p;"
    plant "every surface is the display's" '[name isEqualToString:@"CA Framebuffer"]' "YES"
    plant "the end by the time does not come" "            stops(run);" "            stops(0);"
    plant "the sum begins anew with each picture" "sumAt(note->committed) - note->sum" "sumAt(note->committed) - note->before - gCalls.mark"
    plant "whoever commits has made it" "note->thread != thread || " ""
    # Between the jobs
    plant "a part does not end where its method returns early" "    BROADCOMV3D71_PACE(Drew);
    memset(cells, 0, sizeof(*cells));" "    const uint32_t begun = BroadcomV3D71PacePartBeginning(kPaceDrew);
    memset(cells, 0, sizeof(*cells));" "                BroadcomV3D71AddCells(whole, column * cell, row * cell, column * cell + 1, row * cell + 1);
            }
        }
    }
" "                BroadcomV3D71AddCells(whole, column * cell, row * cell, column * cell + 1, row * cell + 1);
            }
        }
    }
    BroadcomV3D71PacePartEnding(&begun);
"
    plant "a part inside of another counts for both" "        charges(s, mach_absolute_time());
    }
    s->part = before - 1;" "        const uint64_t from = s->since;
        charges(s, mach_absolute_time());
        s->now.of[before - 1] += s->since - from;
    }
    s->part = before - 1;"
    plant "what comes before the first job counts too" "memset(&split, 0, sizeof(split));" "memset(&split, 0, sizeof(split)); split.since = start;"
    plant "the last job's part has the job before it" "        s->before = s->top;" "        static _Thread_local struct BroadcomV3D71PaceSums older; s->before = older; older = s->top;"
    plant "the last job's part begins after the copy that was made for it" "    if (!s->within) {" "    s->within = NO; {"
    plant "another buffer's parts count for the picture" "            if (asked || paced != NULL) {
                outerSplit =" "            if (paced != NULL) {
                outerSplit =" "            if (asked || paced != NULL) {
                BroadcomV3D71PaceSplits(outerSplit);" "            if (paced != NULL) {
                BroadcomV3D71PaceSplits(outerSplit);"
    plant "v3dperf=3 measures as 1 does" "    return way == 1 || way == 2;" "    return way != 0;"
    plant "the flush before vertices are followed counts as following them" "            if (its.programs && !its.uncached) { // else it is no call
                BROADCOMV3D71_PACE(Flushes);" "            if (its.programs && !its.uncached) {"
    plant "a job without its time is not told" "    s->now.of[kPaceUntimed] += !timed;" ""
    plant "a pass whose sorting has no time is not told" " && (draw == NULL || draw->binStart == draw->binEnd || result->binMicroseconds != 0)" " && (draw == NULL || YES)"
    plant "the longest call has the GPU's time in it" "took - MIN(took, gpu)" "took"
    plant "rows that a blit wants back are not counted" "    if (taken != 0) {
        BroadcomV3D71PaceCounts(kPaceTaken, taken);" "    if (taken != 0) {"
    plant "rows that a kernel wrote are not counted" "        if (!later) {
            BroadcomV3D71PaceCounts(kPaceTaken, taken);" "        if (!later) {"
    plant "a start with v3dperf=3 leaves no program 1" "        way = said != NULL && atoi(said) == 3 ? 3" "        way = (said != NULL && atoi(said) == 3) || (booted && strstr(arguments, \"v3dperf=3\") != NULL) ? 3"
    plant "told job by job with v3dperf=3 looking takes nothing" "    const uint64_t began = noted || told != NULL ?" "    const uint64_t began = noted ?"
    exit $missed
fi
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/pacering.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work"
cat > "$work/pacering.metal" <<'EOF'
#include <metal_stdlib>
using namespace metal;
vertex float4 corner(uint id [[vertex_id]]) { return float4(float(id & 1) * 4 - 1, float(id >> 1) * 4 - 1, 0, 1); }
fragment half4 colour() { return half4(0.25, 0.5, 0.75, 1); }
struct Spot { float4 at [[position]]; float2 from; };
vertex Spot spot(uint id [[vertex_id]], const device float4 *corners [[buffer(0)]]) { return {float4(corners[id].xy, 0, 1), corners[id].zw}; }
kernel void fills(texture2d<half, access::write> to [[texture(0)]], uint2 at [[thread_position_in_grid]]) { to.write(half4(1), at); }
fragment half4 shows(Spot spot [[stage_in]], texture2d<half> picture [[texture(0)]]) { constexpr sampler linear(filter::linear); return picture.sample(linear, spot.from); }
EOF
xcrun metal -mmacosx-version-min=26.0 -o "$work/pacering.metallib" "$work/pacering.metal"
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -framework Foundation -framework Metal -framework IOSurface tools/pacering.m "$soft" -o "$work/pacering" 2>&1 \
    | { grep -v "built for newer" || true; }
# each pass a job of its own, each job of 100 us by what the V3D in software says
export V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" V3DCACHE="${V3DCACHE:-}" V3DPERF=1 V3DLOG=1 V3DSOFTMICROS=100+0 V3DJOINED=0 V3DCOPIED=0; failed=0
run() { # <name> <what pacering is to do> [<variable>=<value>...]
    local name="$1" what="$2"; shift 2
    env "$@" V3DPICTURE="$work/$name.asked" perl -e 'alarm 300; exec @ARGV' "$work/pacering" "$work/pacering.metallib" "$what" "$work/$name.notes" > "$work/$name.txt" 2> "$work/$name.log" || { echo "pacering: $name: WRONG: $(tail -1 "$work/$name.txt") $(tail -1 "$work/$name.log")"; failed=1; }
}
run columns columns; run plain plain; run submitted submitted; run submitted265 submitted265; run many many V3DSOFTBREAK=5; run threads threads; run again again V3DPACEFOR=2; run silent silent; run unwanted columns -u V3DPERF
run odd odd V3DSOFTFAIL=1:late; run released released NSZombieEnabled=YES; run letgo released -u V3DPERF NSZombieEnabled=YES; run joined joined V3DJOINED=1 V3DCOPIED=2; run toggled toggled V3DSOFTBREAK=5
run untimed joined V3DSOFTMICROS=0+0; run unsorted joined V3DSOFTMICROS=1+0; run booted joined -u V3DPERF V3DSOFTBOOT="-v v3dperf=3 serial=1"; run booted1 joined V3DPERF=1 V3DSOFTBOOT="v3dperf=3"
run taken0 taken V3DROWS=0; run taken1 taken V3DROWS=1 V3DSTRAIGHT=0
# (everything that is drawn as one, set aside, left out or drawn early on the Pi, at a size that software draws in a moment)
all=(V3DJOINED=1 V3DCOPIED=2 V3DWAITS=3 V3DCOVERED=2 V3DSOFTSKIPS=1 V3DSOFTCALLS=1000)
for way in 3 1; do run "parts$way" parts V3DPERF=$way "${all[@]}" V3DSOFTTIMES="$work/parts$way.times"; done; run told told V3DPERF=3 "${all[@]}" V3DJOINED=0
python3 -I - "$work" "$root/tools/pacering.py" <<'EOF' || failed=1
import csv, re, subprocess, sys
work, reader = sys.argv[1:]; wrong = 0
def check(name, good, what):
    global wrong
    if not good: wrong += 1; print(f"pacering: {name}: WRONG: {what}")
def read(log, *options):
    r = subprocess.run([sys.executable, "-I", reader, log, *options], capture_output=True, text=True); return r.returncode, r.stdout + r.stderr
def table(path): return [{k: int(v) if v != "" else None for k, v in r.items()} for r in csv.DictReader(l for l in open(path) if not l.startswith("#"))]
def notes(name): return [dict(zip("thread surface made0 made1 commit0 commit1 done first before since s1 s2 s3 bad".split(), map(int, l.split()))) for l in open(f"{work}/{name}.notes")]
def got(name, *options):
    code, said = read(f"{work}/{name}.log", f"out={work}/{name}.csv", *options); check(name, code == 0, said.strip()); return table(f"{work}/{name}.csv") if code == 0 else []
low = lambda t: t % 2**32
def within(a, t, b): return t is not None and (t - low(a) + 2) % 2**32 <= (b - a) % 2**32 + 4 # one microsecond each for what is cut off
middle = lambda v: sorted(v)[len(v) // 2]
paced = lambda name: open(f"{work}/{name}.log", errors="replace").read().count("v3dpicture pace")

def outside(name, p, n): # what holds for every picture, however slow this Mac is: each time lies between the program's own
    check(name, n["bad"] == 0, "a command buffer failed")
    check(name, p["surface"] == n["surface"], f"surface {p['surface']}, not {n['surface']}")
    check(name, within(n["made0"], p["made"], n["made1"]), "`made` is not when the buffer was made")
    check(name, within(n["commit0"], p["committed"], n["commit1"]), "`committed` is not when it was committed")
    check(name, within(n["commit0"], p["returned"], n["commit1"]), "`returned` lies outside of the commit")
    check(name, within(p["committed"], p["first_job"], n["done"]) and within(p["first_job"], p["last_job"], n["done"]) and within(p["last_job"], p["ran"], n["done"]), "the run's times are not in their order")
    check(name, p["sorting_us"] + p["drawing_us"] == 100 * p["jobs"], f"{p['drawing_us']} us for {p['jobs']} jobs of 100")
    check(name, p["before_us"] <= n["before"], f"{p['before_us']} us of calls before, where the program waited {n['before']} for them")
    check(name, p["jobs"] != 1 or abs(p["longest_us"] - p["gap_calls_us"] + p["gap_gpu_us"]) <= 1, f"the longest call beyond the GPU's own time is {p['longest_us']} us, and the only one {p['gap_calls_us']} with {p['gap_gpu_us']} of the GPU's")
    check(name, p["since_us"] is None or p["since_us"] <= n["since"], f"{p['since_us']} us of calls while it was encoded, where the program waited {n['since']}")
    check(name, (p["first_call"] is not None) == (n["before"] != 0) and (n["before"] == 0 or within(n["first"], p["first_call"], n["made0"])), f"the first call is not where it was: {p['first_call']}, {low(n['first'])}")

for name in ("columns", "plain", "submitted", "submitted265"):
    ours, own = got(name), notes(name); check(name, len(ours) == len(own) == 9, f"{len(ours)} pictures of {len(own)}: only those into a surface named CA Framebuffer count")
    for p, n in zip(ours, own):
        outside(name, p, n)
        check(name, (p["jobs"], p["passes"], p["draws"]) == (2, 2, 3), f"{p['jobs']} jobs, {p['passes']} passes, {p['draws']} draws, not 2, 2, 3")
        check(name, within(n["s1"], p["first_job"], n["done"]), "the first job began before the wait that is before it was over")
        check(name, within(n["s2"], p["last_job"], n["done"]), "the last job ended before the wait between the two was over")
        check(name, within(n["s3"], p["ran"], n["done"]), "the run ended before the wait behind the last job was over")
        check(name, name == "plain" or within(p["ran"], p["returned"], n["commit1"]), "the commit came back before the run was over")
    # and the other way round, of the middle picture: nothing of a wait stands in another column
    if ours and own:
        pairs = list(zip(ours, own))
        check(name, middle([(p["first_job"] - low(n["s1"])) % 2**32 for p, n in pairs]) < 15000, "the first job comes long after the wait before it")
        check(name, middle([(low(n["s3"]) - p["last_job"]) % 2**32 for p, n in pairs]) < 2**31, "the last job ends after the wait that is behind it")
        check(name, middle([n["before"] - p["before_us"] for p, n in pairs]) < 0.2 * middle([n["before"] for n in own]) + 300, "calls before the buffer are missing")
        check(name, middle([n["since"] - p["since_us"] for p, n in pairs]) < 0.2 * max(n["since"] for n in own) + 300, "calls while it was encoded are missing")
        check(name, name != "plain" or middle([(p["ran"] - p["returned"]) % 2**32 for p, n in pairs]) < 2**31, "a plain commit waited for the run")

ours, own = got("many"), notes("many"); check("many", len(own) == 700 and len(ours) == 512, f"{len(ours)} pictures are left of {len(own)}")
# (from the moment that the commit notes as its end to its real end is a hair's breadth, which counts to the next picture. On a Mac with other work the thread loses its processor just there now and then)
late = [p["before_us"] for p in ours if p["before_us"] != 0]; check("many", len(late) <= 5, f"{len(late)} pictures have calls before them, and there are none: {late[:5]} us")
for p, n in zip(ours, own[-512:]): outside("many", p | {"before_us": 0}, n)
check("many", "700 pictures" in read(f"{work}/many.log")[1] and "188 overwritten" in read(f"{work}/many.log")[1], "the count of all is another")
longest = max(len(l) for l in open(f"{work}/many.log", errors="replace") if "v3dpicture pace" in l); check("many", longest < 1000, f"a line of {longest} letters: the log cuts it off")
print(f"pacering: 512 pictures are {paced('many')} lines, the longest of {longest} letters")

ours, own = got("threads"), notes("threads"); check("threads", len(ours) == len(own) == 125, f"{len(ours)} pictures of {len(own)}")
for thread, count in ((0, 60), (1, 60), (2, 5)): # by the thread: two of them note in any order, and each in its own
    theirs = [n for n in own if n["thread"] == thread]; mine = [next((p for p in ours if within(n["made0"], p["made"], n["made1"]) and p["surface"] == n["surface"]), None) for n in theirs]
    check("threads", len(theirs) == count and None not in mine, f"pictures of thread {thread} are missing")
    for p, n in zip(mine, theirs):
        if p is None: continue
        if thread == 2: # another thread commits them: what was called while they were encoded is not known, and the thread that made them had no picture's return
            check("threads", p["since_us"] is None and within(n["commit0"], p["committed"], n["commit1"]) and within(n["commit0"], p["returned"], n["commit1"]), "a buffer that another thread commits"); continue
        outside("threads", p, n)

ours, own = got("odd"), notes("odd"); check("odd", [n["thread"] for n in own] == [0, 1, 2, 3, 4, 5] + [6] * 20 and len(ours) == 26, f"{len(ours)} pictures of {len(own)}")
for p, n in zip(ours, own):
    kind = "odd %d" % n["thread"]
    check(kind, n["bad"] == (n["thread"] == 0) and p["jobs"] == p["passes"] == p["draws"] == 1, f"{p['jobs']} jobs, {p['passes']} passes, {p['draws']} draws, or the wrong ones failed")
    check(kind, p["gap_untimed"] == (n["thread"] == 0), f"{p['gap_untimed']} jobs without a time")
    if n["thread"] == 6: check(kind, p["since_us"] is None and p["first_call"] is not None and within(n["commit0"], p["committed"], n["commit1"]), f"calls of a thread that has ended: {p['since_us']} us"); continue
    outside(kind, p, n | {"bad": 0})
if len(ours) == 26:
    check("odd", ours[2]["since_us"] > ours[2]["returned"] - ours[2]["committed"] - 2**32 * (ours[2]["returned"] < ours[2]["committed"]) - 5000 and ours[1]["since_us"] > 0.5 * own[1]["since"], "calls between two pictures are missing")
    check("odd", within(p3 := ours[3]["made"], ours[4]["made"], ours[3]["returned"]) and ours[4]["before_us"] >= 4000 and ours[4]["since_us"] >= 2000, "one in the other's handler")
ours, own = got("released"), notes("released"); check("released", len(ours) == len(own) == 5, f"{len(ours)} pictures of {len(own)}")
ours, own = got("joined"), notes("joined"); check("joined", len(ours) == 1 and 0 < ours[0]["jobs"] < 5 and (ours[0]["passes"], ours[0]["draws"]) == (5, 15) and ours[0]["sorting_us"] + ours[0]["drawing_us"] == 100 * ours[0]["jobs"], f"five passes that are fewer jobs: {[(p['jobs'], p['passes'], p['draws']) for p in ours]}")

for name, all_ in ("joined", 0), ("untimed", 1), ("unsorted", 1): check(name, [p["gap_untimed"] for p in got(name)] == [all_ * p["jobs"] for p in got(name)] != [], f"of how many jobs the time is not known: {[(p['gap_untimed'], p['jobs']) for p in got(name)]}")
for name, way in ("parts3", 3), ("parts1", 1), ("booted", 3), ("booted1", 1):
    said = re.findall(r"END .* v3dperf=(\d), (\d+) ns a part, check", open(f"{work}/{name}.log", errors="replace").read()); check(name, len(said) == 1 and int(said[0][0]) == way and 0 < int(said[0][1]) < 20000, f"v3dperf is not {way}, or a part takes no time: {said}")
for name in ("taken0", "taken1"):
    ours, own = got(name), notes(name); check(name, len(ours) == len(own) == 5 and all(n["bad"] == 0 for n in own), f"{len(ours)} pictures of {len(own)}, or a texture that is not filled")
    for p in ours: check(name, (p["jobs"], p["gap_taken"], p["gap_taken_bytes"], p["last_taken"]) == (3, 1, 64 * 64 * 4, 1), f"{p['jobs']} jobs, rows brought back {p['gap_taken']} times, {p['gap_taken_bytes']} bytes, {p['last_taken']} of them before the last job")
said = [float(t) for t in re.findall(r"v3dpicture .*looking what is covered ([\d.]+)", open(f"{work}/told.log", errors="replace").read())]; check("told", len(said) > 5 and max(said) >= 1, f"a wait of 1 ms while it looks what is covered is not told: {said}")

# What lies between the jobs: each wait is in one of the plug-in's methods, and nothing else there takes long. The times of the jobs are those of the V3D in software. So what each part has to have is known, for all of
# it and for what lies before the last job; a job that makes a copy right for the last one belongs to that. (That all parts together are the time between the jobs the reader looks at itself, in every picture)
PARTS = "rest chooses looks joins tracks aside copies covers late lists flushes drew written gives_back others measures".split()
for name, measures in ("parts3", False), ("parts1", True):
    ours, own = got(name), notes(name); check(name, len(ours) == len(own) == 9, f"{len(ours)} pictures of {len(own)}"); over, seen = {}, {}
    if len(ours) != len(own): continue
    jobs = [tuple(map(int, l.split())) for l in open(f"{work}/{name}.times")]; waits = [(w, int(a), int(b)) for w, a, b in (l.split() for l in open(f"{work}/{name}.notes.waits"))]
    for p, n in zip(ours, own):
        check(name, n["bad"] == 0 and within(n["made0"], p["made"], n["made1"]) and within(n["commit0"], p["committed"], n["commit1"]), "another picture, or it failed")
        here = [w for w in waits if n["commit0"] <= w[1] and w[2] <= n["commit1"]]; of = lambda what, since=0, to=2**63: [(a, b) for w, a, b in here if w == what and a >= since and b <= to]
        told, getting = of("told"), of("getting"); inside = lambda t, spans: any(a <= t <= b for a, b in spans)
        mine = [j for j in jobs if n["commit0"] <= j[0] and j[1] <= n["commit1"] and not inside(j[0], told)]; tops = [j for j in mine if not inside(j[0], getting)]
        check(name, len(mine) == p["jobs"] and len(mine) > len(tops) - (n is own[0]) > 2 and tops[-1] == mine[-1], f"{p['jobs']} jobs of {len(mine)}, {len(tops)} of them not for a copy")
        check(name, (p["late_passes"], p["cached_passes"]) == (1, 1), f"{p['late_passes']} passes not final and {p['cached_passes']} with the program's own memory, not one each")
        check(name, len(of("flushed")) > 0, "no memory of the program's own was flushed before its vertices were followed")
        beyond = max((b - a for a, b in mine), default=0) - 100; check(name, p["gap_untimed"] == 0 and beyond - 2 <= p["longest_us"], f"the longest call beyond the GPU's own time: {p['longest_us']} us, not {beyond}; {p['gap_untimed']} jobs without a time"); over.setdefault(("longest", "a picture's call"), []).append(p["longest_us"] - beyond)
        if len(tops) < 2: continue
        for which, since in ("gap", mine[0][0]), ("last", tops[-2][1]):
            last = mine[-1][1]; least = {part: [b - a for a, b in of(part, since, last)] for part in PARTS}
            least["others"] = [b - a - sum(d - c for part in PARTS for c, d in of(part, a, b)) for a, b in of("told", since, last)]; least["calls"] = [b - a for a, b in mine if a >= since]
            # (of what the handler does some is a part of its own, as memory that it lets go of: some microseconds that are not among the others, and more where the thread loses its processor just there)
            for part, spans in least.items():
                has = p[f"{which}_{part}_us"]; seen[which, part] = seen.get((which, part), 0) + (sum(spans) > 0); over.setdefault((which, part), []).append(has - sum(spans))
                check(name, has >= sum(spans) - len(spans) - (500 if part == "others" else 2), f"{part}, {which}: {has} us, and the waits in it are {sum(spans)}")
            made = [s for s in of("copied", since, last) if not any(s[0] <= j[0] <= s[1] for j in mine)]
            counted = tuple(p[f"{which}_{f}"] for f in ("lists_made", "set_aside", "copied")); right = (len(of("listed", since, last)), len(of("set_aside", since, last)), len(made))
            check(name, counted == right, f"lists, copies set aside, copies made, {which}: {counted}, not {right}")
    for (which, part), v in over.items(): check(name, middle(v) < (2000 if part == "rest" else 700), f"{part}, {which}: {middle(v)} us more than the waits in it")
    for part in PARTS + ["calls"]: check(name, (seen.get(("gap", part), 0) == 9) == (measures or part != "measures"), f"{seen.get(('gap', part), 0)} of 9 pictures have a wait in {part}")
    for part in "rest tracks copies covers lists flushes drew written gives_back calls".split(): check(name, seen.get(("last", part), 0) > 6, f"{seen.get(('last', part), 0)} of 9 pictures have a wait in {part} before the last job")
    if not measures: check(name, all(p["gap_measures_us"] == 0 for p in ours) and "v3dperf: " not in open(f"{work}/{name}.log", errors="replace").read(), "V3DPERF=3 measures more than the times")
    check(name, middle([p["gap_copied_bytes"] for p in ours]) == 2 * 128 * 128 * 4 and middle([p["gap_set_aside_bytes"] for p in ours]) >= 84 * 84 * 4, "the bytes of the copies")
    print(f"pacering: {name}: the part with the most beside its waits: " + max((middle(v), f"{part}, {which}: {middle(v)} us") for (which, part), v in over.items())[1])

code, said = read(f"{work}/toggled.log"); names = re.findall(r"(?m)^(\d+\.\d+): (\d+) pictures", said); check("toggled", code == 0 and len(names) > 1, said); by = {}
for n in notes("toggled"): by.setdefault(n["surface"], []).append(n)
for name, count in names:
    ours = got("toggled", "run=" + name) if count != "0" else []
    for p in ours: check("toggled", any(within(n["made0"], p["made"], n["made1"]) and within(n["commit0"], p["committed"], n["commit1"]) and within(n["commit0"], p["returned"], n["commit1"]) and within(p["committed"], p["first_job"], n["done"]) and p["since_us"] <= n["since"] for n in by[p["surface"]]), f"run {name} has a picture that none is")

log = open(f"{work}/again.log", errors="replace").read(); ends = re.findall(r"pace \d+\.(\d+) \d+ END (\d+) pictures of (\d+)", log); own = notes("again")
check("again", ends == [("1", "4", "4"), ("2", "4", "4")] and len(own) == 10, f"the ends are {ends}")
check("again", read(f"{work}/again.log", f"out={work}/again.csv")[0] != 0 and len(got("again", "run=" + re.search(r"pace (\d+\.2)", log)[1])) == 4, "one of two runs is not to be had")
for name in ("silent", "unwanted", "letgo"): check(name, paced(name) == 0 and len(notes(name)) != 0, f"{paced(name)} lines were told although nobody asked, or nothing was drawn")

# The reader: a display's record whose times are known, the clock running over in the middle, a swap without a picture and a picture without one
def fnv(text):
    h = 2166136261
    for c in text.encode(): h = (h ^ c) * 16777619 % 2**32
    return h
start, texts, rows = 2**32 - 10 * 33333, [], []
for i in range(20):
    made = start + i * 33333 + 5000 # begun 3 ms before; commit after 4, first job 1 after it, 12 to the last's end with 9 busy, 0.4 to the run's end, 0.1 to the return, 0.7 to the swap
    texts.append(f"{low(made)},4000,5000,17000,17400,17500,3500,2000,1500,1000,8000,6,12,40,{700 + i % 3} ")
    if i != 5: rows.append((low(made - 3000), low(made + 18200), low(made + 25000), low(made - 3000 - 2083 + 16667 - 600), i % 3 + 4)) # the alarm 0.6 ms before `begun`
    if i == 7: rows.append((low(made + 18300), low(made + 18900), low(made + 25000), low(made + 16000), 4))
end = f"END 20 pictures of 23, 3 not through, in 700 ms, check {fnv(''.join(texts)):08x}"
lines = [f"2026-01-01 WindowServer[1:2] BroadcomV3D71Device: v3dpicture pace 1.1 {n:03} {t}" for n, t in enumerate(["".join(texts[:8]), "".join(texts[8:16]), "".join(texts[16:]), end])]
def write(name, text): open(f"{work}/{name}", "w").write(text); return f"{work}/{name}"
display = write("display.csv", "# made up\nbegun,swap,shown,wanted,make_ms,shown_ms,next_ms,surface\n" + "".join(f"{b},{s},{h},{w},1.0,2.0,,{n}\n" for b, s, h, w, n in rows))
log = write("made-up.log", "\n".join(lines[::-1] + lines[:1])) # in any order, and a line twice
code, said = read(log, f"display={display}", f"out={work}/made-up.csv"); check("reader", code == 0, said)
for what, value in {"the alarm to WindowServer's begin": 0.6, "its begin to our command buffer": 3, "the command buffer to its commit": 4, "of it our calls of weight": 1.5, "the commit to the first job": 1, "the GPU busy": 9,
                    "of it sorting": 1, "between the jobs, with the way into the kernel": 3, "the last job to the commit's return": 0.5, "of it to the end of the run": 0.4, "the return to the swap": 0.7,
                    "together, the alarm to the swap (there are 16.67)": 21.8, "our calls between the picture before and this one's buffer": 2, "of it before WindowServer's begin, at least": 0, "and at most": 0.5}.items():
    check("reader", re.search(rf"(?m)^ *{re.escape(what)} +{value:.2f} +{value:.2f} +{value:.2f}$", said), f"not {value} for \"{what}\":\n{said}")
check("reader", "joined: 19 pictures. Without a swap: 1 while" in said and "Swaps without a picture: 1 while" in said and "4 = 700, 5 = 701, 6 = 702" in said, said)
made = table(f"{work}/made-up.csv"); check("reader", len(made) == 20 and made[9]["made"] > made[10]["made"] and made[5]["swap"] is None and (made[10]["swap"] - made[10]["made"]) == 18200, "the table")
# 120 a second would be too fast for a wrong pair to be told by the time between two alone: the display has not the swap of picture 7, and we have not picture 8, whose swap comes 14 ms after the return of 7
few = [t for i, t in enumerate(texts) if i != 8]; near = [r for r in rows if r[1] not in (low(start + 7 * 33333 + 5000 + 18200), low(start + 7 * 33333 + 5000 + 18900))]
near = [(low(start + 8 * 33333 - 9000), low(start + 7 * 33333 + 5000 + 17500 + 14000), h, w, "") if n == 8 % 3 + 4 and s == low(start + 8 * 33333 + 5000 + 18200) else (b, s, h, w, "") for b, s, h, w, n in near]
end = f"END 19 pictures of 19, 0 not through, in 700 ms, check {fnv(''.join(few)):08x}"
code, said = read(write("few.log", "".join(f"v3dpicture pace 1.1 {n:03} {t}\n" for n, t in enumerate(["".join(few), end]))), "display=" + write("few.csv", "begun,swap,shown,wanted,make_ms,shown_ms,next_ms,surface\n" + "".join(f"{b},{s},{h},{w},1.0,2.0,,{n}\n" for b, s, h, w, n in near)))
check("reader", code == 0 and "joined: 17 pictures. Without a swap: 2 while" in said and "Swaps without a picture: 1 while" in said, "a swap got the picture before its own:\n" + said)
check("reader", "the two clocks: 0 swaps before their commit was back, 0 buffers older" in read(log, f"display={display}")[1], "the clocks are the same, and it says otherwise")
for by, what in {-2000: "19 swaps before their commit was back (the middle one by 1.30 ms), 0 buffers", 5000: "0 swaps before their commit was back, 19 buffers older than WindowServer's begin (the middle one by 2.00 ms)"}.items(): # the display's clock beside ours
    code, said = read(log, "display=" + write("apart.csv", "begun,swap,shown,wanted,make_ms,shown_ms,next_ms,surface,surface_id\n" + "".join(f"{low(b + by)},{low(s + by)},{low(h + by)},{low(w + by)},1.0,2.0,,{n},9{n}\n" for b, s, h, w, n in rows)))
    check("reader", code == 1 and what in said and "the clocks are apart" in said, f"not seen: a clock that is {by} us apart:\n{said}")
# With the parts: 1000 us from job to job more than the GPU's in the calls, 100, 200 ... in the parts, the rest what is left of the 3000 beside the GPU; before the last job a tenth of it
def parted(change=0, untimed=0):
    parts = [100 * k for k in range(1, 16)]; parts = [12000 - 9000 - 1000 - 1500 + change] + [p // 8 for p in parts]
    sums = lambda by: ",".join(str(v // by) for v in parts + [10000, 9000, 16, 2, 204800, 1, 102400, 3, 409600, untimed, 300]); return f",4,5,20,400,{sums(1)},{sums(10)} "
with_parts = [t[:-1] + (parted(untimed=i == 7) if i != 3 else " ") for i, t in enumerate(texts)] # one of them without, whose middle saw the end of the run; and one with a job without its time
def whole(texts): return "".join(f"v3dpicture pace 1.1 {n:03} {t}\n" for n, t in enumerate(texts + [f"END {len(texts)} pictures of 20, 0 not through, in 700 ms, v3dperf=1, 100 ns a part, check {fnv(''.join(texts)):08x}"]))
code, said = read(write("parted.log", whole(with_parts)), f"out={work}/parted.csv"); check("reader", code == 0 and "of 19 pictures" in said, said)
for what, values in {"the calls beyond the GPU's own time": "1.000 1.000 0.100 0.100", "the driver's other measuring (v3dperf=1)": "0.187 0.187 0.018 0.018", "choosing the next pass": "0.012 0.012 0.001 0.001", "times that lists were written": "16.0 16.0 1.0 1.0",
                     "copies the processor made of a texture's rows": "2.0 2.0 0.0 0.0", "times it brought rows back out of a copy": "1.0 1.0 0.0 0.0", "that is of the times above, by 100 ns a part": "0.030 0.030 0.003 0.003",
                     "ms to count these two, before the first job": "0.020 0.020", "the longest of a picture's calls, beyond the GPU": "0.400 0.400", "the calls in the other 18": "1.000 1.000 0.100 0.100", "pictures with a job without its time: 1 of 19": "",
                     "copies set aside": "3.0 3.0 0.0 0.0", "passes that were not final at the commit": "4.0 4.0", "passes with memory of the program's own": "5.0 5.0"}.items():
    check("reader", re.search(rf"(?m)^ *{re.escape(what)} *{' +'.join(map(re.escape, values.split()))}$", said), f"not {values} for \"{what}\":\n{said}")
check("reader", "ms a picture; v3dperf=1: the driver's other measuring" in said, "that it was measured with v3dperf=1 is not said")
made = table(f"{work}/parted.csv"); check("reader", made[3]["gap_calls_us"] is None and made[4]["gap_calls_us"] == 10000 and made[4]["last_copied_bytes"] == 20480 and "swap" in made[4], "the table of the parts")
code, said = read(write("parted.log", whole(with_parts[:5] + [texts[5][:-1] + parted(60)] + with_parts[6:]))); check("reader", code == 1 and "picture 6: its parts are" in said, "not seen: parts that are more than the time between the jobs:\n" + said)
check("reader", "gap_" not in open(f"{work}/made-up.csv").read() and "by parts" not in read(log)[1], "a log without parts is read in another way than before")
for name, text in {"a line is missing": lines[:1] + lines[2:], "a number is another": [lines[0].replace(",40,", ",41,", 1)] + lines[1:], "no end": lines[:3], "cut off": [lines[0][:-9]] + lines[1:]}.items():
    check("reader", read(write("spoiled.log", "\n".join(text)))[0] == 1, f"not seen: {name}")
sys.exit(wrong != 0)
EOF
[ $failed = 0 ] && echo "pacering: ok: each time in its column, the last 512 of 700, two threads, pictures that overlap, fail or are let go of, passes drawn as one, stopped twice and by the time, each part of what lies between the jobs, and nothing without the switch" || { echo "pacering: FAILED"; exit 1; }
