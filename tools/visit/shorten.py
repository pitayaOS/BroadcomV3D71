#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""shorten.py <job-*.txt>... --lists <folder> --left <file> [--from <n>] [--times]: jobs of tools/soft that ran with V3DSOFTSKIPS=1, for a GPU without the kext. Between a job's two halves the
kext shortens the renderer's list to the groups of tiles that have something in them (BroadcomV3D71/V3DTiles.cpp). Linux runs both halves in one go: so here the list is in the job's memory from
the start, as the V3D in software had it shortened, and the job ends where that one ends.
--left: the names of the jobs that are to run come into this file. A job of which nothing is left to draw is not among them, nor one before the n-th (--from).
--times: only for the time that a job takes: what is right after it is left out, and all its memory is said to be the GPU's own, so that visit-linux.py compares nothing.
It prints how many jobs were shortened and how many are left."""
import argparse
import glob
import os
import sys

RUN = 64


def order_of(path):
    with open(path) as f:
        return next((int(line.split()[2]) for line in f if line.startswith("# order ")), None)


def shortened(path, lines, skips):
    """The job's lines with the list in its memory; None if no group is left"""
    left, top, right, bottom, where = skips[5:]
    groups = (right - left) * (bottom - top)
    first = where // RUN * RUN
    page = bytearray(groups * 3 + 1 + 2 * RUN)
    for what in ("@", "right "):  # as it was before the job, and what the job (here: V3DTiles::shorten()) made of it
        for line in lines:
            if line.startswith(what):
                address, data = (line[len(what):].split() + [""])[:2]
                address = int(address, 16)
                a, b = max(address, first), min(address + len(data) // 2, first + len(page))
                if a < b:
                    page[a - first:b - first] = bytes.fromhex(data[(a - address) * 2:(b - address) * 2])
    k, named = where - first, 0
    while page[k] == 23 and named < groups:
        if not (left <= page[k + 1] < right and top <= page[k + 2] < bottom):
            sys.exit("shorten.py: FAILED: %s: a group outside of the pass" % path)
        k, named = k + 3, named + 1
    if page[k] != 13:
        sys.exit("shorten.py: FAILED: %s: the shortened list has no end" % path)
    if named == 0:
        return None
    end = first + k + 1
    spans = [line.split() for line in lines if line.startswith("span ")]
    if not any(int(w[1], 16) <= where and end <= int(w[1], 16) + int(w[2], 16) for w in spans):
        sys.exit("shorten.py: FAILED: %s: the list is in no memory of the job" % path)
    out = [" ".join(lines[0].split()[:3] + ["%x" % end]) + "\n", "# shortened, before: " + lines[0]]  # (for meaning.py)
    for line in lines[1:]:  # what shorten() wrote is there before the job now, and is none of the job's writing any more
        if line.startswith("right "):
            _, address, data = line.split()
            address = int(address, 16)
            if address < end and where < address + len(data) // 2:
                for r in range(0, len(data) // 2, RUN):
                    if not (address + r < end and where < address + r + RUN):
                        out.append("right %x %s\n" % (address + r, data[r * 2:(r + RUN) * 2]))
                continue
        out.append(line)
    out.append("@%x %s\n" % (where, bytes(page[where - first:k + 1]).hex()))
    return out


def main():
    p = argparse.ArgumentParser()
    p.add_argument("jobs", nargs="+")
    p.add_argument("--lists", required=True)
    p.add_argument("--left", required=True)
    p.add_argument("--from", dest="first", type=int, default=1)
    p.add_argument("--times", action="store_true")
    said = p.parse_args()
    theirs = {order_of(path): path for path in glob.glob(os.path.join(said.lists, "*.txt"))}
    names, short, none = [], 0, 0
    for path in sorted(said.jobs):
        number = int(os.path.basename(path)[4:-4])
        if number < said.first:
            continue
        if number - 1 not in theirs:
            sys.exit("shorten.py: FAILED: the plug-in wrote no file of %s" % path)
        with open(theirs[number - 1]) as f:
            skips = next(([int(w, 16) for w in line.split()[1:11]] for line in f if line.startswith("skips ")), None)
        with open(path) as f:
            lines = f.readlines()
        if skips is not None and (skips[7] - skips[5]) * (skips[8] - skips[6]) > 1:  # (V3DTiles::canShorten())
            lines = shortened(path, lines, skips)
            if lines is None:
                none += 1
                continue
            short += 1
        if said.times:
            spans = [line.split() for line in lines if line.startswith("span ")]
            lines = [line for line in lines if not line.startswith(("right ", "picture ", "numbers "))]
            lines += ["own %s %s compared by nobody: for its time alone\n" % (w[1], w[2]) for w in spans]
        with open(path, "w") as f:
            f.writelines(lines)
        names.append(os.path.basename(path))
    with open(said.left, "w") as f:
        f.writelines(name + "\n" for name in names)
    print("%d jobs, %d with a shortened list; %d had nothing to draw" % (len(names), short, none))


main()
