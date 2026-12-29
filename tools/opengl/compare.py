# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""compare.py <folder of this Mac> <folder of a Pi>: the pictures of tools/opengl/drawings.c, 64 x 64 of RGBA8. For each that is not the same: how many pixels
differ by more than 2 of 255, by how much at most, and how many of them lie at an edge (a neighbour of theirs on the Mac is as they are here): those are the
GPUs' own ways to place corners. A drawing with others is marked. "coverage" differs by itself: Apple's M4 leaves the inversion out."""
import glob, os, sys
mac, pi = sys.argv[1:]
SIDE, same, marked = 64, 0, 0
paths = sorted(glob.glob(f"{mac}/*.rgba"))
for path in paths:
    name = os.path.basename(path)[:-5]
    if not os.path.exists(f"{pi}/{name}.rgba"):
        print(f"{name}: MISSING"); marked += 1; continue
    a, b = open(path, "rb").read(), open(f"{pi}/{name}.rgba", "rb").read()
    at = lambda p, x, y: p[4 * (SIDE * y + x):4 * (SIDE * y + x) + 4]
    far = lambda p, q: max(abs(i - j) for i, j in zip(p, q))
    differ = [(x, y) for y in range(SIDE) for x in range(SIDE) if far(at(a, x, y), at(b, x, y)) > 2]
    if not differ:
        same += 1; continue
    inside = [(x, y) for x, y in differ if all(far(at(b, x, y), at(a, x + i, y + j)) > 8 for i in (-1, 0, 1) for j in (-1, 0, 1)
                                               if 0 <= x + i < SIDE and 0 <= y + j < SIDE)]
    most = max(far(at(a, *p), at(b, *p)) for p in differ)
    marked += bool(inside)
    first = (inside or differ)[0]
    print(f"{name}: {len(differ)} pixels differ, by {most} at most, {len(inside)} of them not at an edge{' <--' if inside else ''}; "
          f"at {first}: {tuple(at(b, *first))}, and on the Mac {tuple(at(a, *first))}")
print(f"compare: {same} of {len(paths)} pictures are the same, {marked} to look at")
