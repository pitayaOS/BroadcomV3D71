#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""hiddenlog.py <log with "v3dpicture" lines>...: what BroadcomV3D71Hidden.c would leave out of the pictures that were really drawn, by what the log says of each draw, and what could be left out at most.

tools/recorded.sh draws such pictures again, but with rectangles where WindowServer has frames, and with programs of its own; here nothing is drawn, and the draws are those of the log:
- which draws the driver looks at at all: the first 64 of a pass, and as many vertices as -seesWhatIsCovered allows for the tiles that are covered (this is that loop once more, and has to be kept like it)
- both for tiles of 64 x 32 (with a colour that lives in the tiles alone, or 8 bytes a pixel) and of 64 x 64, of which fewer vertices are allowed
- of a draw of one rectangle its reach and what it covers are known. One of several that is plain colour is a window's face with smooth edges: it is taken twice, "surely" (it covers nothing) and "maybe" (its whole
  rectangle). Any other of several is a frame: only its sides, 8 pixels wide
- "at most": every pixel of draws of one rectangle that lies under a later sure cover and that nobody reads in between, whatever it would cost to leave it out
Pixels are in areas of 64 x 64; work is areas times the draw's instructions. Nothing of the log's names comes out."""
import ctypes, os, re, subprocess, sys, tempfile
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MOST_REACHES, MOST_BOXES, TILES_FOR_A_VERTEX, MOST_VERTICES, MOST_CUT, AREAS_FOR_A_VERTEX, MOST_FOR_HIDDEN = 64, 128, 16, 64, 32, 4, 96

class Box(ctypes.Structure): _fields_ = [(n, ctypes.c_uint16) for n in ("left", "top", "right", "bottom")] + [("covers", ctypes.c_uint8), ("drawn", ctypes.c_bool)]
class Layer(ctypes.Structure): _fields_ = [("boxes", ctypes.POINTER(Box)), ("count", ctypes.c_uint8), ("window", Box), ("whole", ctypes.c_bool), ("spares", ctypes.c_bool), ("reads", ctypes.c_bool), ("unknown", ctypes.c_bool), ("instructions", ctypes.c_uint16)]
class Hidden(ctypes.Structure): _fields_ = [("draw", ctypes.c_uint32), ("windows", ctypes.c_uint8), ("at", Box * 4), ("pixels", ctypes.c_uint32)]

def box(text, word):
    m = re.search(word + r" \((-?\d+), (-?\d+)\)-\((-?\d+), (-?\d+)\)", text)
    return tuple(int(v) for v in m.groups()) if m else None

def pictures(path):
    now = None
    for line in open(path, errors="replace"):
        m = re.search(r"v3dpicture \d+\.\d+ (.*)", line.rstrip("\n"))
        if not m: continue
        t = m[1]
        if t.startswith("BEGIN"): now = [t]
        elif now is not None:
            if t.startswith("  ..."): now[-1] += t[5:]
            else: now.append(t)
            if t.startswith("END"): yield now; now = None

def job(lines):
    """The draws of the passes into the screen that are drawn as one, in their order"""
    draws, on, n = [], False, 0
    for t in lines:
        if m := re.match(r"P(\d+): into T(\d+)", t): on, n = m[2] == "0" and "drawn together" in t, 0
        elif on and (m := re.match(r'P(\d+) d(\d+): "[^"]*" \S+ / (\S+?), (\d+) instructions, (\d+) lookups(.*)', t)):
            rest, window = m[6], box(t, "window") or (0, 0, 3840, 2160)
            draws.append(dict(job=int(m[1]), n=n, second="attachment_clear" in m[3], instructions=int(m[4]), plain=int(m[5]) == 0 and int(m[4]) <= 9, vertices=int(re.search(r"(\d+) vertices", rest)[1]), window=window, reach=box(t, "reaches"), covers=box(t, "covers within"),
                              opaque="opaque" in rest, reads="reads the tile" in rest, looked=False)); n += 1
    return draws

def looked(draws, tiles):
    """-seesWhatIsCovered: which draws' vertices are followed"""
    first = [d for d in draws if d["opaque"]]
    wide, high = (max(d["window"][k + 2] for d in first) - min(d["window"][k] for d in first) for k in (0, 1))
    worth, vertices, boxes = wide * high // (tiles[0] * tiles[1]) // TILES_FOR_A_VERTEX, 0, 0
    last, more, followed = 0, 0, 0
    for covering in (True, False):
        beyond = False
        for i, d in enumerate(draws):
            if d["opaque"] != covering: continue
            vertices += d["vertices"]; beyond |= MOST_BOXES - boxes < 2 or vertices > worth
            if beyond:
                if covering or i >= last or MOST_BOXES - boxes < 2: break
                if d["second"] or d["reads"] or not d["plain"] or d["vertices"] > min(more, MOST_VERTICES): continue
                more -= d["vertices"]
            followed += d["vertices"] if d["vertices"] <= MOST_VERTICES else 0
            boxes += 1 + (d["covers"] is not None)
            if d["covers"] and not d["second"]:
                c = d["covers"]; worth += (c[2] - c[0]) // tiles[0] * ((c[3] - c[1]) // tiles[1]) // TILES_FOR_A_VERTEX
                last = i; more = min(max(more, (c[2] - c[0]) * (c[3] - c[1]) // 4096 // AREAS_FOR_A_VERTEX), MOST_FOR_HIDDEN)
            d["looked"] = d["reach"] is not None and d["vertices"] <= MOST_VERTICES
    return followed, worth, boxes

def plan(library, draws, maybe):
    layers, kept, found = (Layer * len(draws))(), [], (Hidden * len(draws))()
    for i, d in enumerate(draws):
        own = []
        if d["looked"]:
            l, t, r, b = d["reach"]
            whole = d["vertices"] == 6 or d["plain"] or r - l < 32 or b - t < 32
            own = [Box(l, t, r, b, 0, True)] if whole else [Box(l, t, r, t + 8, 0, True), Box(l, b - 8, r, b, 0, True), Box(l, t + 8, l + 8, b - 8, 0, True), Box(r - 8, t + 8, r, b - 8, 0, True)]
            if d["covers"] and (d["vertices"] == 6 or maybe): own.append(Box(*d["covers"], 1, False))
        array = (Box * max(len(own), 1))(*own); kept.append(array)
        layers[i] = Layer(array if own else None, len(own), Box(*d["window"], 0, False), False, not d["second"] and not d["reads"], d["reads"], False, d["instructions"])
    return found, library.BroadcomV3D71Hides(layers, len(draws), False, found, len(draws), MOST_CUT)

def at_most(draws):
    """In squares of 8 x 8 pixels, of which one is covered only if all of it is"""
    side = 8; across, down = 3840 // side, 2160 // side
    under, areas, work = bytearray(across * down), 0, 0
    for d in reversed(draws):
        r = d["reach"] or d["window"]
        xs, ys = range(max(r[0], 0) // side, min(-(-r[2] // side), across)), range(max(r[1], 0) // side, min(-(-r[3] // side), down))
        single = d["reach"] is not None and (d["vertices"] == 6 or d["plain"]) and not d["second"] and not d["reads"]
        hidden = sum(sum(under[y * across + xs.start:y * across + xs.stop]) for y in ys) * side * side / 4096 if single else 0
        areas += hidden; work += hidden * d["instructions"]
        if d["reads"]:
            for y in ys: under[y * across + xs.start:y * across + xs.stop] = bytes(len(xs))
        elif d["covers"] and d["vertices"] == 6 and not d["second"]:
            c = d["covers"]; xs = range(-(-c[0] // side), c[2] // side)
            for y in range(-(-c[1] // side), c[3] // side): under[y * across + xs.start:y * across + xs.stop] = b"\1" * len(xs)
    return areas, work

def main():
    if len(sys.argv) < 2: sys.exit(__doc__)
    with tempfile.TemporaryDirectory() as folder:
        name = os.path.join(folder, "hidden.dylib")
        subprocess.run(["xcrun", "clang", "-O2", "-dynamiclib", "-I" + os.path.join(ROOT, "BroadcomV3D71MTLDriver"), "-o", name, os.path.join(ROOT, "BroadcomV3D71MTLDriver/BroadcomV3D71Hidden.c")], check=True)
        library = ctypes.CDLL(name)
        library.BroadcomV3D71Hides.argtypes = [ctypes.POINTER(Layer), ctypes.c_uint32, ctypes.c_bool, ctypes.POINTER(Hidden), ctypes.c_uint32, ctypes.c_uint32]
        n = 0
        for path in sys.argv[1:]:
            for lines, tiles in ((l, t) for l in pictures(path) for t in ((64, 32), (64, 64))):
                draws = job(lines); n += tiles == (64, 32)
                noted = [d for d in draws if d["n"] < MOST_REACHES]
                for d in draws: d["looked"] = False
                followed, worth, boxes = looked(noted, tiles)
                print(f"picture {n}, tiles of {tiles[0]} x {tiles[1]}: {followed} vertices; {len(draws)} draws in the joined job, {len(noted)} noted, {sum(d['looked'] for d in noted)} followed, as {worth} vertices are allowed; {sum(d['vertices'] for d in noted if d['vertices'] > MOST_VERTICES)} vertices are counted for draws that are never followed, having more than {MOST_VERTICES}")
                for what, maybe in (("surely", False), ("maybe", True)):
                    found, count = plan(library, noted, maybe)
                    out = [f"{noted[h.draw]['job']}.{noted[h.draw]['n']}: {h.windows or 'left out'}{' windows' if h.windows else ''}, {h.pixels / 4096:.0f} areas" for h in found[:count]][::-1]
                    print(f"  {what}: {sum(h.pixels for h in found[:count]) / 4096:.0f} areas, {sum(h.pixels * noted[h.draw]['instructions'] for h in found[:count]) / 4096:.0f} areas x instructions ({'; '.join(out)})")
                areas, work = at_most(draws)
                print(f"  at most: {areas:.0f} areas, {work:.0f} areas x instructions")

if __name__ == "__main__": main()
