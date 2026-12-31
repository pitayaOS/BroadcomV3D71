#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# filmkept.sh <soft.dylib>: programs for known numbers that one process keeps for the next (tools/filmlife.m, "kept"), by our plug-in on the V3D in software. The first process shows a film with one setting for long
# and passes another at its end; the second shows the same and has to find the first setting's program from its first pictures on, without making it, and not the other's; the third comes with a setting that nobody
# had, and must not be given what is there. Each picture has to be what it is without any such programs.
#
set -euo pipefail; unset V3DKNOWNNOW V3DKNOWN V3DLATENUMBERS; cd "$(dirname "$0")/.."; [ $# = 1 ] || { sed -n '6,8p' "$0"; exit 2; }
soft="$1"; work=build/filmkept; rm -rf "$work"; mkdir -p "$work/kept" "$work/none"; failed=0
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/films.metallib" tools/films.metal
xcrun clang -fobjc-arc -O1 -g -Wall -Wextra -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/filmlife.m -o "$work/filmlife"
run() { # <name> <case> <pictures> <folder> [<what the environment has>...]
    local name="$1" case="$2" pictures="$3" folder="$4"; shift 4
    env V3DCACHE="$PWD/$folder" V3DLOG=1 V3DPATCH=10 V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" "$@" DYLD_INSERT_LIBRARIES="$soft" "$work/filmlife" "$work/films.metallib" "$case" "$pictures" \
        > "$work/$name.txt" 2> "$work/$name.log" || { echo "filmkept: FAILED: $name ended early"; failed=1; }
}
run off kept 220 "$work/none" V3DKNOWN=0; run other-off other 40 "$work/none" V3DKNOWN=0
run first kept 220 "$work/kept"; run second kept 220 "$work/kept"; run third other 40 "$work/kept"
run general kept 60 "$work/kept" V3DLATENUMBERS=0
/usr/bin/python3 -I - "$work" <<'END' || failed=1
import re, sys
work, wrong = sys.argv[1], 0
def fail(text):
    global wrong
    wrong += 1; print(f"filmkept: FAILED: {text}")
def pictures(name): return open(f"{work}/{name}.txt").read().splitlines()
def counts(name):
    m = re.search(r"made (\d+), of no use (\d+), kept before (\d+), draws without (\d+), with (\d+)", open(f"{work}/{name}.log", errors="replace").read())
    return dict(zip(("made", "useless", "found", "without", "with"), map(int, m.groups()))) if m else fail(f"{name} says nothing of its programs") or {}
for name, of in ("first", "off"), ("second", "off"), ("third", "other-off"):
    if not pictures(name) or pictures(name) != pictures(of): fail(f"{name}: other pictures than without such programs")
a, b, c, g = counts("first"), counts("second"), counts("third"), counts("general")
print(f"first: {a}\nsecond: {b}\nthird: {c}\nwithout late numbers: {g}")
if a["found"] != 0 or a["made"] < 2: fail("the first process has to make a program for each of the two settings, and finds none")
if b["found"] != 1: fail("the second has to find the one that was long in use, and not the one that was only passed")
if b["made"] >= a["made"] or b["without"] >= a["without"]: fail("the second makes as many as the first, or draws as much without")
if c["found"] != 1 or c["with"] > 40 - 8: fail("the third is given a program of other numbers")
if g["found"] != 0: fail("V3DLATENUMBERS=0 finds some")
sys.exit(wrong != 0)
END
[ $failed = 0 ] && echo "filmkept: ok" || { echo "filmkept: FAILED"; exit 1; }
