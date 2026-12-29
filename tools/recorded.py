#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""recorded.py scenes <scale> [<log>...]   pictures of WindowServer, told by "v3dpicture" lines (BroadcomV3D71Told.h), as plain lines that tools/recorded.m draws again: the same passes, targets, sizes, places in
                                        heaps, windows, and places in the pictures that are read. Each picture once, though several logs have it; with 2 as the scale as a screen of twice the size has it. A log
                                        holds what other programs show: what comes out of one stays where the log is. Without a log: a picture that is made up here.
recorded.py many <n>                    a pass with so many textures after others that load and store, for the time that encoding takes
recorded.py count <what recorded said> <what it said>...   for each picture and each way of drawing it: jobs, areas of 64 x 64 loaded, stored in rows, stored for sampling, tiles sorted, and what that takes
                                        a V3D 7.1.7 by the measured rates (V3DSOFTTILES)"""
import re, sys
BOX = r"\((-?\d+), (-?\d+)\)-\((-?\d+), (-?\d+)\)"
LOAD, STORE, COPY, SORT = 1.4, 1.4, 1.25, 0.1  # us of an area, and of a tile of the frame

def made_up():
    """Five passes into the screen: corners are read, of two windows and at the same place of a heap, then glass, and at last a part of the other screen is copied, as WindowServer does it with what
    has changed there since. Twice, into one screen and into the other"""
    head = "1 levels, 1 slices"
    into = lambda n, what, how, size, more="": [f"P{n:02}: into {what} level 0 slice 0 ({how}, stores rows, stores the copy){more}; {size}, tiles of 64 x 64, {0 if more else 1} colours without memory left out"]
    draw = lambda n, d, kind, reach, sample="nothing", looks="", vertices=6: [f'P{n:02} d{d:02}: "" corner / frag, 9 instructions, 1 lookups, {kind}; {vertices} vertices x 1; reaches {reach} window (0, 0)-(800, 600); samples {sample}'] + (
        [f"P{n:02} d{d:02}: looks at {looks};"] if looks else [])
    lines = ["BEGIN: 8 jobs, 5 passes into T0, made up", f'T0 = 800 x 600, format 80, {head}, surface 1 "CA Framebuffer"', f"T1 = 84 x 84, format 80, {head}, in a heap at 0", f"T2 = 800 x 600, format 115, {head}, no memory of its own",
             f"T3 = 256 x 256, format 80, {head}", f"T4 = 128 x 128, format 80, {head}, in a heap at 65536", f'T5 = 800 x 600, format 80, {head}, surface 2 "CA Framebuffer"']
    lines += into(0, "T0", "loads", "800 x 600") + draw(0, 0, "opaque", "(100, 80)-(500, 420)", "0:T3", "T3 (0, 0)-(256, 256)") + draw(0, 1, "blends", "(90, 70)-(510, 430)")
    lines += into(1, "T1", "begins with anything", "84 x 84") + draw(1, 0, "opaque", "(0, 0)-(84, 84)", "0:T0", "T0 (98, 78)-(144, 124) (456, 78)-(502, 124) (98, 376)-(144, 422) (456, 376)-(502, 422)", 24)
    lines += into(2, "T0", "loads", "800 x 600", " and T2 level 0 slice 0 (begins with anything, stores nothing)") + draw(2, 0, "opaque", "(100, 80)-(500, 420)").copy()
    lines[-1] = lines[-1].replace("corner / frag", "corner / attachment_clear")
    lines += draw(2, 1, "blends, reads the tile", "(100, 80)-(142, 122)", "0:T1", "T1 (0, 0)-(44, 44)") + draw(2, 2, "blends", "(420, 260)-(760, 560)", "0:T3", "T3 (0, 0)-(256, 256)")
    lines += into(3, "T1", "begins with anything", "84 x 84") + draw(3, 0, "opaque", "(0, 0)-(84, 42)", "0:T0", "T0 (418, 258)-(464, 304) (716, 258)-(762, 304)", 12)
    lines += into(4, "T0", "loads", "800 x 600") + draw(4, 0, "blends", "(420, 260)-(762, 302)", "0:T1", "T1 (0, 0)-(84, 44)")
    lines += into(5, "T4", "clears", "128 x 128") + draw(5, 0, "opaque", "(0, 0)-(128, 128)", "0:T0", "T0 (430, 290)-(560, 420)").copy()
    lines[-2] = lines[-2].replace("1 lookups", "4 lookups")
    lines += into(6, "T0", "loads", "800 x 600") + draw(6, 0, "blends, drops pixels", "(430, 290)-(560, 420)", "0:T4 1:T1", "T4 (0, 0)-(128, 128); T1 (0, 0)-(84, 44)")
    lines += into(7, "T0", "loads", "800 x 600") + draw(7, 0, "opaque", "(440, 300)-(640, 500)", "0:T5", "T5 (440, 300)-(640, 500)")
    turned = {"surface 1": "surface 2", "surface 2": "surface 1"}
    return [(1, lines), (2, ["BEGIN: the same into the other screen"] + [re.sub("surface [12]", lambda m: turned[m[0]], t) for t in lines[1:]])]

def pictures(path):
    text = {}
    for line in open(path, errors="replace"):
        m = re.search(r"v3dpicture (\d+)\.(\d+) (.*)", line)
        if m: text.setdefault(int(m[1]), {})[int(m[2])] = m[3].rstrip()
    for number in sorted(text):
        lines = []
        for n in sorted(text[number]):  # those that were cut are put together again
            if text[number][n].startswith("  ...") and lines: lines[-1] += text[number][n][5:]
            else: lines.append(text[number][n])
        yield number, lines

def textures(lines):
    got = {}
    for t in lines:
        m = re.match(r"T(\d+) = (\d+) x (\d+), format (\d+), (\d+) level", t)
        if m:
            heap, screen = re.search(r"in a heap at (\d+)", t), re.search(r'surface (\d+) "CA Framebuffer"', t)
            got[int(m[1])] = dict(w=int(m[2]), h=int(m[3]), format=int(m[4]), levels=int(m[5]), heap=int(heap[1]) if heap else -1, screen=int(screen[1]) if screen else -1, less="no memory" in t, grows=bool(screen) or "no memory" in t)
    return got

def passes(lines, tex):
    jobs = []
    for t in lines:
        m = re.match(r"P(\d+): into (.*)", t)
        if m:
            into = [(int(x), int(l), how) for x, l, how in re.findall(r"T(\d+) level (\d+) slice \d+ \(([^)]*)\)", m[2].split("; ")[0])]
            size, tile, dropped = re.search(r"; (\d+) x (\d+), tiles of (\d+) x (\d+)", t), None, re.search(r"(\d+) colours without memory left out", t)
            jobs.append(dict(n=int(m[1]), to=into[0][0], level=into[0][1], begins="L" if "loads" in into[0][2] else "C" if "clears" in into[0][2] else "D", w=int(size[1]), h=int(size[2]), tile=(int(size[3]), int(size[4])),
                             dropped=int(dropped[1]) if dropped else 0, less=into[1][0] if len(into) > 1 else -1, runs=[], draws=[]))
            tex[into[0][0]]["grows"] = True
            continue
        m = re.match(r"P\d+ tiles (.*)", t)
        if m:  # those that had something in them, in runs of a row
            last, j = 0, jobs[-1]
            for y, bits in re.findall(r"(\d+):([0-9a-f]+|=)", m[1]):
                last = last if bits == "=" else int(bits, 16)
                for run in re.finditer("1+", bin(last)[:1:-1]):
                    j["runs"].append((run.start() * j["tile"][0], int(y) * j["tile"][1], min(run.end() * j["tile"][0], j["w"]), min((int(y) + 1) * j["tile"][1], j["h"])))
            continue
        m = re.match(r'P\d+ d\d+: "[^"]*" (\S+) / (\S+), \d+ instructions, (\d+) lookups(.*)', t)
        if m:
            rest, j = m[4], jobs[-1]
            kind = "c" if "attachment_clear" in m[2] else "t" if "reads the tile" in rest else "g" if "drops" in rest else "b" if "blends" in rest else "o"
            window, reach, sampled = re.search("window " + BOX, rest), re.search("(?:reaches|reach all of) " + BOX, rest), re.search(r"; samples ([^;]*)", rest)
            hands = re.search(r"hand on (\S+)\.\.(\S+) (\S+)\.\.(\S+)", rest)
            j["draws"].append(dict(kind=kind, lookups=int(m[3]), window=tuple(map(int, window.groups())) if window else (0, 0, j["w"], j["h"]), reach=tuple(map(int, reach.groups())) if reach else (0, 0, 0, 0),
                                   samples=[int(x) for x in re.findall(r":T(\d+)", sampled[1])][:3] if sampled else [], looks={}, hands=tuple(map(float, hands.groups())) if hands and "?" not in hands[0] else None))
            continue
        m = re.match(r"P\d+ d\d+: looks at (.*)", t)
        if m:  # with a pixel or two more on each side
            for part in m[1].split(";"):
                q = re.match(r" ?T(\d+) (.*)", part)
                if q: jobs[-1]["draws"][-1]["looks"][int(q[1])] = None if "anywhere" in q[2] else [tuple(map(int, b)) for b in re.findall(BOX, q[2])]
            continue
        m = re.match(r"P\d+ d\d+: if these are parts of T0 it asks for its pixels (.*)", t)
        if m: jobs[-1]["draws"][-1]["looks"][0] = [tuple(int(float(x)) for x in b) for b in re.findall(r"\((-?[\d.]+), (-?[\d.]+)\)-\((-?[\d.]+), (-?[\d.]+)\)", m[1])]
    return jobs

def split(box, n):
    """A box for each place that is read: beside one another, as Core Animation has them"""
    l, t, r, d = box
    x, y = (l + r) // 2, (t + d) // 2
    if n == 2: return [(l, t, x, d), (x, t, r, d)] if r - l >= d - t else [(l, t, r, y), (l, y, r, d)]
    if n == 4: return [(l, y, x, d), (x, y, r, d), (l, t, x, y), (x, t, r, y)]
    return [(l, t + (d - t) * i // n, r, t + (d - t) * (i + 1) // n) for i in range(n)]

def within(box, runs):
    """Of a box what is in these tiles, those below one another together; a frame around a window reaches no more than its sides"""
    got = []
    for l, t, r, d in ((max(box[0], q[0]), max(box[1], q[1]), min(box[2], q[2]), min(box[3], q[3])) for q in runs):
        above = next((i for i, q in enumerate(got) if (q[0], q[2], q[3]) == (l, r, t)), None)
        if l < r and t < d and above is not None: got[above] = (l, got[above][1], r, d)
        elif l < r and t < d: got.append((l, t, r, d))
    return got if 0 < len(got) <= 64 else [box]

def scenes(scale, logs):
    every = {}
    for name, all in [("made-up", made_up())] if not logs else [(path, pictures(path)) for path in logs]:
        for number, lines in all:
            if len(lines) > len(every.get(lines[0], (0, 0, []))[2]): every[lines[0]] = (name, number, lines)  # the whole one, where another log ends in it
    for k, (name, number, lines) in enumerate(every.values()):
        tex = textures(lines)
        jobs = passes(lines, tex)
        by = {i: scale if t["grows"] else 1 for i, t in tex.items()}
        print(f"PICTURE {k}-{number} {len(jobs)}")
        for i, t in tex.items(): print("TEXTURE", i, t["w"] * by[i], t["h"] * by[i], t["format"], t["levels"], t["heap"] * scale * scale if t["heap"] >= 0 else -1, t["screen"], int(t["less"]))
        for j in jobs:
            print("PASS", j["to"], j["level"], j["w"] * scale, j["h"] * scale, j["begins"], j["dropped"], j["less"])
            for d in j["draws"]:
                looks, unknown = [], False
                for i in d["samples"]:
                    if i not in tex or tex[i]["less"]: continue
                    boxes, hands, t = d["looks"].get(i), d["hands"], tex[i]
                    unknown |= i in d["looks"] and boxes is None
                    if not boxes: boxes = [(int(max(hands[0], 0) * t["w"]), int(max(hands[2], 0) * t["h"]), int(min(hands[1], 1) * t["w"]), int(min(hands[3], 1) * t["h"]))] if hands and i not in d["looks"] else [(0, 0, t["w"], t["h"])]
                    looks.append((i, [tuple(x * by[i] for x in b) for b in boxes]))
                quads = split(d["reach"], max([len(b) for _, b in looks] + [1]))
                if len(quads) == 1 and tex[j["to"]]["screen"] >= 0 and j["runs"]:
                    quads = within(quads[0], j["runs"])
                    l, t, r, b = d["reach"]
                    share = lambda q, z: tuple(int(z[k % 2] + (q[k] - (l, t)[k % 2]) * (z[k % 2 + 2] - z[k % 2]) / max((r - l, b - t)[k % 2], 1)) for k in range(4))
                    looks = [(i, [share(q, z[0]) for q in quads]) for i, z in looks]
                print("DRAW", d["kind"], int(unknown), int(d["lookups"] >= 4), *(x * scale for x in d["window"]), len(quads), *(x * scale for q in quads for x in q), len(looks), *(x for i, b in looks for x in [i] + [y for q in range(len(quads)) for y in b[q % len(b)]]))
        print("END")

def many(count, targets=10):
    """Not a picture: several passes that load and store, and then one with so many textures. What it takes to encode it has to grow with them, not with their square"""
    print(f"PICTURE many {targets + 1}\nTEXTURE 0 1920 1080 80 1 -1 1 0")
    for i in range(1, targets): print(f"TEXTURE {i} 256 256 80 1 -1 -1 0")
    for i in range(count): print(f"TEXTURE {100 + i} 16 16 80 1 -1 -1 0")
    for i in range(targets): print(f"PASS {i} 0 {'256 256' if i else '1920 1080'} L 0 -1\nDRAW o 0 0 0 0 200 200 1 10 10 100 100 0")
    print("PASS 0 0 1920 1080 L 0 -1")
    for i in range(count): print(f"DRAW b 0 0 0 0 1920 1080 1 {i % 60 * 30} {i // 60 * 30} {i % 60 * 30 + 16} {i // 60 * 30 + 16} 1 {100 + i} 0 0 16 16")
    print("END")

def count(paths):
    ways = []
    for path in paths:
        got, own = {}, None
        for line in open(path, errors="replace"):
            m = re.match(r"PICTURE (\S+)", line)
            if m: own = got.setdefault(m[1], [0] * 5)
            m = re.match(r"softtiles: a frame of \d+ x \d+, (\d+) tiles.*; ([\d.]+) areas of 64 x 64 loaded, ([\d.]+) stored in rows, ([\d.]+) in blocks", line)
            if m and own is not None: own[:] = [a + b for a, b in zip(own, (1, *(float(m[k]) for k in (2, 3, 4, 1))))]
        ways.append(got)
    ms = lambda v: (v[1] * LOAD + v[2] * STORE + v[3] * COPY + v[4] * SORT) / 1000
    text = lambda v: f"{v[0]:5.1f} jobs, {v[1]:6.0f} loaded, {v[2]:6.0f} in rows, {v[3]:6.0f} for sampling, {v[4]:6.0f} sorted: {ms(v):5.2f} ms"
    for name in ways[0]: print(f"{name}: " + " | ".join(text(w[name]) for w in ways if name in w))
    print("a picture: " + " | ".join(text([sum(v[k] for v in w.values()) / len(w) for k in range(5)]) for w in ways if w))

if sys.argv[1] == "scenes": scenes(int(sys.argv[2]), sys.argv[3:])
elif sys.argv[1] == "many": many(int(sys.argv[2]))
elif sys.argv[1] == "count": count(sys.argv[2:])
