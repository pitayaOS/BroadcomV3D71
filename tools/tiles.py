#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# tiles.py <this Mac's pictures> <ours> <the log of ours>: compares what tools/tiles.m has drawn, for tools/tiles.sh, and in how many jobs
import collections, os, struct, sys

def half(h):
    return struct.unpack("<e", struct.pack("<H", h))[0]

mac, ours, log = sys.argv[1:4]
same = count = 0
for file in sorted(os.listdir(mac)):
    a = open(f"{mac}/{file}", "rb").read()
    try:
        b = open(f"{ours}/{file}", "rb").read()
    except OSError:
        b = b""
    kind, wide, high, each = struct.unpack("<4I", a[:16])
    count += 1
    if len(a) != len(b) or a[:16] != b[:16]:
        print(f"{file[:-4]}: FAILED: there is no picture, or one of another size")
        continue
    far = []
    for i in range(16, len(a), each):
        p, q = a[i:i + each], b[i:i + each]
        if p == q:
            continue
        if kind == 0:  # bytes, which two ways to round may leave 2 apart
            off = any(abs(x - y) > 2 for x, y in zip(p, q))
        elif kind == 2:
            off = any(abs(half(x) - half(y)) > 0.004 for x, y in zip(struct.unpack("<4H", p), struct.unpack("<4H", q)))
        elif kind == 3:
            off = any(abs(x - y) > 0.004 for x, y in zip(struct.unpack("<4f", p), struct.unpack("<4f", q)))
        else:
            off = True
        if off:
            far.append((i - 16) // each)
    if far:
        k = 16 + far[0] * each
        words = lambda x: " ".join(f"{w:08x}" for w in struct.unpack(f"<{each // 4}I", x[k:k + each]))
        print(f"{file[:-4]}: FAILED: {len(far)} of {wide * high} pixels, the first at {far[0] % wide}, {far[0] // wide}: {words(b)}, where this Mac's GPU has {words(a)}")
    else:
        same += 1
print(f"tiles: {same} of {count} pictures as with this Mac's GPU")
# A pass is one job, for its data never leave the tile. It goes on in another where a function reads memory that one before it wrote, other than for its own pixel: no picture of the GPU in
# software would show it if it did not, as that one draws a triangle after the other, and a V3D several at once
MORE = {"lent": 4, "lent-data": 4, "leaves": 2, "paints": 2}
jobs, case = collections.OrderedDict(), None
for line in open(log, errors="replace"):
    if line.startswith("case "):
        case = line.split()[1]
        jobs[case] = 0
    elif "a job is done" in line and case is not None:
        jobs[case] += 1
wrong = [f"{case} has {n} jobs, not {MORE.get(case, 1)}" for case, n in jobs.items() if n != MORE.get(case, 1)]
print("tiles: FAILED: " + "; ".join(wrong) if wrong else f"tiles: {len(jobs)} passes in {sum(jobs.values())} jobs, as many as there have to be")
sys.exit(same != count or count == 0 or wrong != [])
