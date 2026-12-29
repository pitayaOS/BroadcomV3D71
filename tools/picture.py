#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""picture.py <log> [<picture>]: reads the lines "v3dpicture" (BroadcomV3D71Told.h) and says, for each picture: the passes into the screen with their tiles, how many different ones they are, what is
read of the screen between them and in which tiles, whether a pass could wait for the next one (and why not), and what the ways are worth by the measured costs of a tile."""
import re, sys
LOAD, STORE, PASS = 2.1, 1.8, 450.0        # us: a tile's load and store (measured on a V3D 7.1.7), and what a pass costs beside its tiles (fitted to measured passes of many sizes at 3840 x 2160)
text = {}
for line in open(sys.argv[1], errors="replace"):
    m = re.search(r"v3dpicture (\d+)\.(\d+) (.*)", line)
    if m: text.setdefault(int(m[1]), {})[int(m[2])] = m[3].rstrip()
def rows(line):                            # "3:ff0 4:=" as a set of (column, row)
    got, last = set(), 0
    for y, bits in re.findall(r" (\d+):([0-9a-f]+|=)", line):
        last = last if bits == "=" else int(bits, 16)
        got |= {(x, int(y)) for x in range(last.bit_length()) if last >> x & 1}
    return got
for number in sorted(text):
    if len(sys.argv) > 2 and int(sys.argv[2]) != number: continue
    lines = []
    for n in sorted(text[number]):         # those that were cut are put together again
        t = text[number][n]
        if t.startswith("  ...") and lines: lines[-1] += t[5:]
        else: lines.append(t)
    missing = max(text[number]) + 1 - len(text[number])
    print(f"\nPICTURE {number}{'' if lines[-1] == 'END' else ' (its end is missing)'}{f', {missing} LINES MISSING' if missing else ''}\n  {lines[0]}")
    jobs = {}
    for t in lines:
        m = re.match(r"([PJ])(\d+)", t)
        if not m: continue
        j = jobs.setdefault(int(m[2]), dict(kind=m[1], groups=set(), tiles=set(), asks=[], samples=set(), into=set(), draws=0, blurs=0, last=""))
        rest = t[len(m[0]):]
        if rest.startswith(": into"):
            j["last"] = t
            head = rest.split(";")[0]
            j["into"] = {x for x, how in re.findall(r"(T\d+) level \d+ slice \d+ \(([^)]*)\)", head) if "stores rows" in how}
            j["first"] = re.search(r"T\d+|its own", head)[0]
            j["loads"], j["copy"] = "(loads" in head.split(" and ")[0], "stores the copy" in head
            j["tile"] = tuple(map(int, re.search(r"tiles of (\d+) x (\d+)", rest).groups()))
            g = re.search(r"groups of (\d+) x (\d+)", rest)
            j["group"] = tuple(map(int, g.groups())) if g else (1, 1)
            j["samples"] = set(re.findall(r"T\d+", rest.rsplit("; samples", 1)[1]))
            j["bars"] = (["it has a depth or stencil"] if "depth or stencil" in head else []) + (["it resolves"] if "resolves" in head else []) + (["it stores no copy"] if not j["copy"] else [])
            j["others"] = re.findall(r"(?:T\d+|its own) level \d+ slice \d+ \(([^)]*)\)", head)[1:]
            j["late"] = int(re.search(r"(\d+) made as it runs", rest)[1])
            j["all"] = "is told of all" in rest
            j["spared"] = int((re.search(r"(\d+) of them without a load", rest) or [0, 0])[1])
        elif rest.startswith(" groups"): j["groups"] = rows(rest)
        elif rest.startswith(" tiles"): j["tiles"] = rows(rest)
        elif re.match(r" d\d+: looks at", rest):
            of = re.search(r" T0( nowhere| anywhere|[-()\d, ]+)", rest)
            if of and "anywhere" not in of[1]:
                j["told"] = j.get("told", 0) + 1
                j["asks"] += [tuple(map(int, b)) for b in re.findall(r"\((\d+), (\d+)\)-\((\d+), (\d+)\)", of[1])]
        elif re.match(r" d\d+:", rest):
            j["draws"] += 1
            if re.search(r"samples[^;]*:T0\b", rest) : j["readers"] = j.get("readers", 0) + 1
        m = re.search(r"of these sorting ([\d.]+) and drawing ([\d.]+)", rest)
        w = re.search(r"buffers written (\d+), textures written (\d+), counts (\w+)", rest)
        if w and w.groups() != ("0", "0", "no"): j["bars"] = j.get("bars", []) + ["it writes buffers or textures, or counts"]
        if m: j["sort"], j["draw"] = map(float, m.groups())
        if rest.startswith(": no pass"): j["samples"] = set(re.findall(r"T\d+", rest.split("its textures:")[1]))
    order = sorted(jobs)
    also = [t for t in lines if t.startswith("T0 ALSO")]
    screen = [k for k in order if jobs[k]["kind"] == "P" and jobs[k].get("first") == "T0"]
    unit = {k: jobs[k]["group"][0] * jobs[k]["group"][1] * jobs[k]["tile"][0] * jobs[k]["tile"][1] / 4096 for k in screen}
    area = lambda k: {(x * jobs[k]["group"][0] * jobs[k]["tile"][0] // 64 + a, y * jobs[k]["group"][1] * jobs[k]["tile"][1] // 64 + b) for x, y in jobs[k]["groups"]
                      for a in range(max(jobs[k]["group"][0] * jobs[k]["tile"][0] // 64, 1)) for b in range(max(jobs[k]["group"][1] * jobs[k]["tile"][1] // 64, 1))}
    areas = {k: area(k) for k in screen}
    drawn, union = sum(map(len, areas.values())), set().union(*areas.values()) if areas else set()
    ms = sum(jobs[k].get("sort", 0) + jobs[k].get("draw", 0) for k in screen)
    print(f"  {len(screen)} passes into T0, {len(order) - len(screen)} other jobs; {drawn} areas of 64 x 64 drawn, {len(union)} different ones; {ms:.2f} ms of the GPU")
    twice = sum(len(areas[k]) for k in screen if jobs[k]["copy"])
    held, asked, unknown = None, set(), False
    comes_again = copies_needed = 0
    for n, k in enumerate(screen):
        j = jobs[k]
        nxt = screen[n + 1] if n + 1 < len(screen) else None
        between = [b for b in order if nxt is not None and k < b < nxt]
        print(f"  P{k:02}: {len(areas[k]):4} areas, {j['spared']} groups without a load, {j['draws']:3} draws ({j['late']} late), sorting {j.get('sort', 0):.2f} drawing {j.get('draw', 0):.2f} ms, copy {'yes' if j['copy'] else 'no'}"
              f", samples {' '.join(sorted(j['samples'])) or 'nothing'}")
        if nxt is None: continue
        why, need = [], set()
        for b in between:
            if jobs[b]["kind"] == "J": why.append(f"J{b:02} is no pass"); continue
            if "T0" in jobs[b]["samples"]:
                if jobs[b].get("told", 0) != jobs[b].get("readers", 0) or not jobs[b].get("all"): why.append(f"P{b:02} reads the screen, and where is not known")
                for l, t, r, d in jobs[b]["asks"]:
                    need |= {(x, y) for x in range(l // 64, (r + 63) // 64) for y in range(t // 64, (d + 63) // 64)}
            clash = jobs[b]["into"] & (j["samples"] - {"T0"})
            if clash: why.append(f"P{b:02} writes {' '.join(sorted(clash))}, which P{k:02} samples")
        why += j.get("bars", []) + [f"of P{nxt:02}: {x}" for x in jobs[nxt].get("bars", []) if "copy" not in x]
        if any("clears" in x or "loads" in x for x in jobs[nxt].get("others", [])): why.append(f"P{nxt:02} clears or loads another colour")
        if also: why.append("T0 is there as other textures: " + "; ".join(also))
        if not jobs[nxt]["loads"]: why.append(f"P{nxt:02} does not load")
        if "T0" in j["samples"]: why.append("it samples the screen itself")
        again = len(areas[k] & areas[nxt])
        comes_again += again
        need &= areas[k]
        copies_needed += len(need)
        gx, gy = j["group"][0] * j["tile"][0] // 64, j["group"][1] * j["tile"][1] // 64
        grouped = len({(x // max(gx, 1), y // max(gy, 1)) for x, y in need}) * max(gx, 1) * max(gy, 1)
        print(f"       then P{nxt:02}: {again} of them again; between: {len(between)} jobs, which read {len(need)} of these areas ({grouped} in whole groups). "
              + ("It could wait" if not why else "It cannot wait: " + "; ".join(why)))
    # What was drawn as one, and in part before that (BroadcomV3D71Together.h)
    sums = dict(loaded=0, stored=0, twice=0, sorted=0)
    for t in lines:
        w = re.match(r"(TOGETHER|ALONE|EARLY|BROUGHT)[^:]*: .*?(\d+) areas of 64 x 64, sorted into (\d+) tiles", t)
        if w:
            sums["loaded"] += int(w[2]); sums["sorted"] += int(w[3]); sums["stored"] += int(w[2]) * ("stores rows" in t); sums["twice"] += int(w[2]) * ("stores the copy" in t)
        if w or "cannot wait" in t or t.startswith("TOGETHER took"): print("  " + t)
    if sums["loaded"]: print("  " + ", ".join(f"{n} areas {how}" for how, n in sums.items() if how != "sorted") + f"; {sums['sorted']} tiles sorted")
    if not screen: continue
    # A pass that waits over several reads: what it samples must not be written until it is drawn at last
    for k in screen:
        for b in order:
            clash = jobs[b]["into"] & (jobs[k]["samples"] - {"T0"}) if b > k else set()
            if clash: print(f"  P{k:02} can wait no longer than until {jobs[b]['kind']}{b:02}, which writes {' '.join(sorted(clash))} again")
    print(f"  by {LOAD} us a load, {STORE} a store, {PASS / 1e3} ms a pass: the copy only where it is read {max(twice - copies_needed, 0) * STORE / 1e3:.2f} ms; at most, if all passes were one and reading cost nothing, "
          f"{((len(screen) - 1) * PASS + (drawn - len(union)) * (LOAD + STORE) + max(twice - len(union), 0) * STORE) / 1e3:.2f} ms")
