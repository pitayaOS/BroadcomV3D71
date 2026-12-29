#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""graph-compare.py [--known <list>] [--of <prefix>] [--log <our run's log>] <this Mac's numbers> <ours> [<operation>...]: compares the lines of tools/graph.m or tools/nets.m from two GPUs.

An operation is RIGHT if every number is as this Mac's GPU has it: apart by 2 in 1000 at most (half floats, and the sums of many), or by 0.0005; five times that for a
calculation that is in half floats throughout (<operation>_half). It is REFUSED if our run ended with an
error or an exception, which the program hears of. All else is WRONG IN SILENCE, the one thing that must not be; that, and an operation that is missing, is an error of this script,
and so is one that is refused and is not known to be: else a driver that refuses everything would pass.
A line "<prefix><operation> <how many numbers, or any> <why>" in the list makes a known fault of it, which is told and counts for nothing; with "refused" in the place of the number it may
only be refused."""
import argparse
import os
import re
import sys


def lines(path):
    """By the operation, which is the first word; an error stands between it and the last colon that numbers follow"""
    found = {}
    for line in open(path, errors="replace") if os.path.exists(path) else ():
        if m := re.match(r"\w+", line):
            found[m[0]] = re.sub(r"^\w+:?", "", line.rstrip("\n"))
    return found


def main():
    p = argparse.ArgumentParser(usage=__doc__)
    p.add_argument("--known", default=""), p.add_argument("--of", default=""), p.add_argument("--log", default="")
    p.add_argument("here"), p.add_argument("ours"), p.add_argument("names", nargs="*")
    args = p.parse_args()
    known = {name: (float("inf") if most == "any" else -1 if most == "refused" else int(most), why.strip()) for name, most, why in (line.split(None, 2) for line in open(args.known) if line.strip() and not line.startswith("#"))} if args.known else {}
    want, got = lines(args.here), lines(args.ours)
    ends = dict(m.groups() for l in open(args.log, errors="replace") if (m := re.match(r"(\w+): (took too long|ended the program)$", l))) if args.log else {}
    count = {"right": 0, "refused with a message": 0, "known to be wrong": 0, "WRONG IN SILENCE": 0, "REFUSED, which is new": 0, "MISSING": 0}
    names = args.names or list(want)
    for name in names:
        most, why = known.get(args.of + name, (-1, ""))
        if name not in want or name not in got:
            verdict, text = "MISSING", "this Mac's GPU has no numbers" if name not in want else ends.get(name, "no numbers of ours")
        elif said := re.search(r"(?:ERROR|THROWN).*", got[name]):
            verdict, text = "refused with a message" if why else "REFUSED, which is new", said[0][:400]
        else:
            a, b = ([float(x) for x in t.split()] for t in (want[name], got[name]))
            wrong = [i for i, (x, y) in enumerate(zip(a, b)) if not (x == y or abs(x - y) <= max(5e-4, 2e-3 * max(abs(x), abs(y))) * (5 if name.endswith("_half") else 1) or (x != x and y != y))]
            verdict = "right" if not wrong and len(a) == len(b) and a else "known to be wrong" if len(wrong) <= most else "WRONG IN SILENCE"
            text = f"{len(wrong)} of {len(a)} numbers" + (f", the first is number {wrong[0]}: {b[wrong[0]]:g}, not {a[wrong[0]]:g}" if wrong else f"; {len(b)} are there")
        count[verdict] += 1
        if verdict != "right":
            print(f"{args.of}{name}: {verdict}: {text}")
            if verdict == "known to be wrong":
                print(f"    {why}")
        elif why:
            print(f"{args.of}{name}: is right now: take it out of {args.known}")
    print(f"operations: {count['right']} of {len(names)} right" + "".join(f", {n} {what}" for what, n in count.items() if n and what != "right"))
    sys.exit(count["WRONG IN SILENCE"] + count["REFUSED, which is new"] + count["MISSING"] != 0)


if __name__ == "__main__":
    main()
