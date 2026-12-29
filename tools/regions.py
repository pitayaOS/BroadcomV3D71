#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""regions.py <file of V3DREADS> [-f] [-n]: whether the rectangles that the plug-in has named for each draw have every pixel that the V3D in software then read for it (tools/regions.sh).
Of a pass come first the plug-in's lines, "texture <memory> <address> <level>" and "draw <record> <memory> <which texture> <function> ...", then the GPU's, "read <record> <address> <level> <line> <first> <end>".
It says how many draws were known, how much more than what was read was named, and each pixel that was not. -f: for each fragment function too. -n: the functions are those of
tools/regions.metal: where one whose name begins with "known" looks has to be known most of the time, and that of an "unknown" one never. Exit 1: there was one, or nothing was compared.
As a module: check(lines) gives the same numbers."""
import collections, sys


class Told:
    def __init__(self):
        self.draws = self.known = self.reads = self.named = self.wrong = self.untold = 0
        self.why = collections.Counter()
        self.functions = collections.defaultdict(collections.Counter)  # by the fragment function's name: how often known, or why not
        self.first = []          # what was read and not named


def check(lines):
    out = Told()
    passes, now = [], None
    for line in lines:
        w = line.split()
        if not w:
            continue
        if w[0] == "pass":
            now = {"textures": collections.defaultdict(set), "draws": collections.defaultdict(list), "reads": collections.defaultdict(list)}
            passes.append(now)
        elif now is None:
            continue
        elif w[0] == "texture":
            now["textures"][w[2], w[3]].add(w[1])
        elif w[0] == "draw":
            boxes = None if len(w) > 5 and w[5] == "unknown" else [tuple(int(n) for n in b.split(",")) for b in w[5:]]
            now["draws"][w[1], w[2], w[3]].append((boxes, " ".join(w[6:]) if boxes is None else "", w[4]))
        elif w[0] == "read":
            now["reads"][w[1], w[2], w[3]].append(tuple(int(n) for n in w[4:]))
    for p in passes:
        read_of = collections.defaultdict(list)  # by draw and memory: what was read there by whatever address
        told = {(record, memory) for record, memory, _ in p["draws"]}
        for (record, address, level), runs in p["reads"].items():
            memories = p["textures"].get((address, level))
            if memories is None:
                out.untold += 1
                out.first.append(f"draw {record} reads level {level} at {address}, of which the plug-in told nothing")
                continue
            for memory in memories:
                read_of[record, memory] += runs
                if (record, memory) not in told:
                    out.untold += 1
                    out.first.append(f"draw {record} reads {memory}, and the plug-in did not tell of the draw")
        # each texture for itself, those over the same memory too: whichever is asked about, the answer has to hold for the memory
        for (record, memory, _), said in p["draws"].items():
            runs = read_of.get((record, memory), [])
            if not runs and all(b == [] for b, _, _ in said):
                continue                        # a texture of another draw
            out.draws += 1
            of = out.functions[said[0][2]]
            unknown = [why for b, why, _ in said if b is None]
            if unknown:
                out.why[unknown[0]] += 1
                of[unknown[0]] += 1
                continue
            out.known += 1
            of["known"] += 1
            boxes = [b for bs, _, _ in said for b in bs]
            for y, first, end in runs:
                out.reads += end - first
                left = [(first, end)]
                for l, t, r, b in boxes:
                    if t <= y < b:
                        left = [part for a, e in left for part in ((a, min(e, l)), (max(a, r), e)) if part[0] < part[1]]
                for a, e in left:
                    out.wrong += e - a
                    if len(out.first) < 40:
                        out.first.append(f"draw {record} ({said[0][2]}) reads {memory} line {y}, {a} to {e - 1}, outside of {boxes}")
            out.named += sum((r - l) * (b - t) for l, t, r, b in boxes)
    return out


if __name__ == "__main__":
    t = check(open(sys.argv[1], errors="replace"))
    for line in t.first[:12]:
        print("WRONG:", line)
    print(f"{t.draws} times a draw reads a texture, {t.known} known, {t.draws - t.known} unknown; {t.reads} pixels read, {t.named} named; {t.wrong} read and not named, {t.untold} not told")
    for why, n in t.why.most_common():
        print(f"  {n} unknown: {why}")
    if "-f" in sys.argv:
        for name, how in sorted(t.functions.items()):
            print(f"  {name}: " + ", ".join(f"{n} {what}" for what, n in how.most_common()))
    bad = 0
    for name, how in sorted(t.functions.items()) if "-n" in sys.argv else []:
        looks, all_ = how["its function looks where only it knows"], sum(how.values())
        if looks != 0 if name.startswith("known") else how["known"] != 0:
            print(f"WRONG: {name}: {dict(how)}")
            bad += 1
        if name.startswith("known") and all_ >= 20 and how["known"] < all_ / 5:
            print(f"WRONG: {name} is hardly ever known: {dict(how)}")
            bad += 1
    sys.exit(bad != 0 or t.wrong != 0 or t.untold != 0 or t.known == 0)
