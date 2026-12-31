#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""hiddenpaints.py <said with every draw> <said without what is hidden>: whether it pays, by what the V3D in software painted (V3DSOFTPAINTS) and not by what the driver thinks. Of two runs of the same program, with
V3DHIDDEN=0 and without: for each picture (a line "PICTURE") or each stretch of jobs (JOBS=1: job by job) what was painted, and what the driver's own lines say was spared (V3DTOGETHER=1, or "hidden:" and "recorded:" for all).
Areas of 64 x 64 pixels; steps are instructions for squares of four pixels, in millions. A V3D sorts triangles into tiles: "sorted" is how many times one is put into a tile's list"""
import re, sys


def read(path):
    pictures, name, all_ = [], "", None
    for line in open(path, errors="replace"):
        if m := re.match(r"PICTURE (\S+)", line): pictures.append(dict(name=m[1], jobs=[], said=0.0, left=0, cut=0))
        elif m := re.match(r"softpaints: a frame of (\d+) x (\d+) in tiles of (\d+) x (\d+), (\d+) draws, (\d+) vertices, (\d+) triangles in (\d+) tiles; (\d+) pixels, (\d+) squares, (\d+) tiles, (\d+) steps", line):
            if not pictures: pictures.append(dict(name="all", jobs=[], said=0.0, left=0, cut=0))
            pictures[-1]["jobs"].append([int(v) for v in m.groups()])
        elif (m := re.search(r"of which (\d+) are left out and (\d+) drawn around what covers them: (\d+) areas", line)) and pictures:
            p = pictures[-1]; p["left"] += int(m[1]); p["cut"] += int(m[2]); p["said"] += int(m[3])
        elif m := re.search(r"(\d+) draws left out, (\d+) drawn around what covers them, (\d+) (cells|pixels) less", line): all_ = (int(m[1]), int(m[2]), int(m[3]) if m[4] == "cells" else round(int(m[3]) / 4096))
    return pictures, all_


def main():
    if len(sys.argv) != 3: sys.exit(__doc__)
    (one, _), (two, all_) = read(sys.argv[1]), read(sys.argv[2])
    wrong, sums = 0, [[0] * 8 for _ in range(2)]
    for a, b in zip(one, two):
        s = [[sum(j[k] for j in p["jobs"]) for k in range(4, 12)] for p in (a, b)]
        for k in range(8):
            sums[0][k] += s[0][k]; sums[1][k] += s[1][k]
        draws, vertices, triangles, sorted_, pixels, squares, tiles, steps = zip(*s)
        same = [(j[0], j[1]) for j in a["jobs"]] == [(j[0], j[1]) for j in b["jobs"]]
        print(f"{a['name']}: painted {pixels[0] / 4096:.0f} areas and {pixels[1] / 4096:.0f}, {(pixels[0] - pixels[1]) / 4096:.0f} less; the driver says {b['said']:.0f} ({b['left']} left out, {b['cut']} cut); steps {steps[0] / 1e6:.1f} and {steps[1] / 1e6:.1f} M, "
              f"{100 * (1 - steps[1] / max(steps[0], 1)):.0f} % less; draws {draws[0]} and {draws[1]}, vertices {vertices[0]} and {vertices[1]}, sorted {sorted_[0]} and {sorted_[1]}, tiles with a draw {tiles[0]} and {tiles[1]}; {len(a['jobs'])} and {len(b['jobs'])} jobs{'' if same else ', OTHER JOBS'}")
    # job by job, where both have the same ones: who has more than before
    a, b = ([j for p in ps for j in p["jobs"]] for ps in (one, two))
    if [j[:4] for j in a] == [j[:4] for j in b]:
        for k, what in ((5, "vertices"), (7, "sorted"), (8, "pixels"), (9, "squares of 2 x 2"), (10, "tiles with a draw"), (11, "steps")):
            more = [(y[k] - x[k], n, x[k], y[k]) for n, (x, y) in enumerate(zip(a, b)) if y[k] > x[k]]
            if more: print(f"{len(more)} of {len(a)} jobs have more {what} than before, the most job {max(more)[1] + 1}: {max(more)[2]} and {max(more)[3]}")
    else: print("the jobs are not the same ones")
    print(f"all: painted {sums[0][4] / 4096:.0f} areas and {sums[1][4] / 4096:.0f}, {(sums[0][4] - sums[1][4]) / 4096:.0f} less; the driver says {all_}; steps {sums[0][7] / 1e6:.1f} and {sums[1][7] / 1e6:.1f} M; vertices {sums[0][1]} and {sums[1][1]}, sorted {sums[0][3]} and {sums[1][3]}, tiles with a draw {sums[0][6]} and {sums[1][6]}")


if __name__ == "__main__":
    main()
