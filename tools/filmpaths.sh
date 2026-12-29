#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# filmpaths.sh <soft.dylib>: a film whose numbers change between the encoding of its draw and its job, in every way that Metal has (tools/filmpaths.m), by our plug-in on the V3D in software: with a program
# for known numbers wherever there can be one, and without any. The pictures have to be the same bytes, and with other numbers other ones; and most cases have to have had such a program.
#
set -euo pipefail; unset V3DKNOWNNOW V3DKNOWN; cd "$(dirname "$0")/.."; [ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
soft="$1"; work=build/filmpaths; rm -rf "$work"; mkdir -p "$work"; failed=0
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/filmpaths.metallib" tools/filmpaths.metal
xcrun clang -fobjc-arc -O1 -g -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal -framework IOSurface tools/filmpaths.m -o "$work/filmpaths"
run() { # <name> <what the environment has>...
    local name="$1"; shift
    env "$@" V3DLOG=1 V3DCACHE= V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/filmpaths" "$work/filmpaths.metallib" "$work/$name" > "$work/$name.txt" 2> "$work/$name.log" \
        || echo "filmpaths: FAILED: $name ended early"
}
for chip in 10 7; do run "now-$chip" V3DKNOWNNOW=1 V3DPATCH=$chip & run "off-$chip" V3DKNOWN=0 V3DPATCH=$chip & wait; done
python3 - "$work" <<'END' || failed=1
import collections, re, sys
work, wrong = sys.argv[1], 0
def fail(text):
    global wrong
    wrong += 1
    print(f"filmpaths: FAILED: {text}")
def lines(name): return [l.rstrip("\n") for l in open(f"{work}/{name}.txt")]
def programs(name):
    found, now = collections.Counter(), 0
    for l in open(f"{work}/{name}.log", errors="replace"):
        now += "with known numbers" in l
        if l.startswith("case "): found[l.split()[1]], now = now, 0
    return found
NONE = {"first", "first-far", "part", "part-after", "pointed"}  # numbers that the pass itself writes, parts, and those behind an address
for chip in "10", "7":
    now, off, made = lines(f"now-{chip}"), lines(f"off-{chip}"), programs(f"now-{chip}")
    if len(off) != 28 * 6 + 6 or len(now) != len(off): fail(f"patch {chip}: {len(now)} and {len(off)} pictures")
    for a, b in zip(now, off):
        if a != b: fail(f"patch {chip}: {a}, and without programs for known numbers {b}")
        if "error" in b or "FAILED" in b: fail(f"patch {chip}: {b}")
    sums = {l.split()[0]: l.split()[1] for l in off}
    for case in ("kernel", "queue", "surface", "first", "part-after", "list-first"):  # the job had the numbers of its time
        if len({sums.get(f"{case}-{n}") for n in range(6)}) != 5 or any(sums.get(f"{case}-{n}") != sums.get(f"processor-{n}") for n in range(6)): fail(f"patch {chip}: {case} has not the numbers that it should have")
    without = {case for case in made if made[case] == 0}
    if len(made) != 28 or without != NONE: fail(f"patch {chip}: cases without a program for known numbers: {sorted(without)}")
    if sum(programs(f"off-{chip}").values()): fail("V3DKNOWN=0 leaves some")
    print(f"patch {chip}: {len(now)} pictures, {sum(made.values())} programs for known numbers")
sys.exit(wrong != 0)
END
[ $failed = 0 ] && echo "filmpaths: ok" || { echo "filmpaths: FAILED"; exit 1; }
