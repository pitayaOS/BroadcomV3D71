#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""tiledata.py [-v]: a pixel's own data in the tile ([[imageblock_data]]) and functions of tiles (compiler/tiledata.c), without a V3D: the programs of
tools/tiledata.metal run in build/qpu-run for every pixel of a small picture, one draw after the other over the same tile, and each member of each pixel is
compared with what it has to be, worked out here. Fails too where a function is translated that is to be refused. Needs build/airc and build/qpu-run
(tools/qpu-run.sh), and Metal's compiler; no GPU is used. What it cannot show: that a V3D keeps the order of draws, holds the data between them, and keeps it
apart from the attachments. That needs a V3D."""
import os
import re
import struct
import subprocess
import sys
import tempfile

os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
W, H, CODE, UNIFORMS, BUFFER, ASIDE, LENT, TILE = 24, 8, 0x100000, 0x200000, 0x300000, 0x400000, 0x500000, 0x1000000
# Metal's tiles of 8 x 4 pixels, 3 of them one beside the other and 2 one below the other, each with 512 bytes of the pass's threadgroup memory: from 16 on for index 1, from 256
# on for index 3. The words of V3DC_PARAMETER that say so (compiler/pipeline.h: enum v3dc_tile_word)
TW, TH, EACH = 8, 4, 512
WORDS = {16: 0, 33: TW - 1, 34: TH - 1, 35: 3, 36: 2, 37: W // TW, 38: H // TH, 39: EACH, 98: LENT + 16, 100: LENT + 256}
K = (0.5, 0.25, 0.75, 1.0)
wrong = []


def check(name, good, what=""):
    if not good:
        wrong.append(name)
    if not good or "-v" in sys.argv:
        print(f"tiledata: {name} {'ok' if good else 'FAILED'} {what if not good else ''}")


def run(*args, **more):
    return subprocess.run(args, capture_output=True, text=True, env={**os.environ, **{k: str(v) for k, v in more.items()}})


with tempfile.TemporaryDirectory() as work:
    source = open("tools/tiledata.metal").read()
    # each function in a module of its own, as Metal hands them over: the others' entry points are left out

    def module(name):
        text = re.sub(r"^(vertex|fragment|kernel) (\S+ (\w+)\()", lambda m: m.group(0) if m.group(3) == name else "static " + m.group(2), source, flags=re.M)
        if name != "own": # (whose variable is one of an entry point alone)
            text = re.sub(r"^static void own\(.*\n", "", text, flags=re.M)
        path = f"{work}/{name}"
        open(path + ".metal", "w").write(text)
        made = run("xcrun", "-sdk", "macosx", "metal", "-std=metal3.2", "-w", "-c", "-o", path + ".air", path + ".metal")
        if made.returncode:
            sys.exit("tiledata.py: " + made.stderr[:2000])
        return path + ".air"

    whole = module("whole")
    tiles = {n: bytearray(16 * W * H) for n in (0, 4, 5, 6, 7)}
    lent = bytearray(EACH * (W // TW) * (H // TH))

    def program(name, tile=0, targets=1, samples=1, allow=4):
        out = f"{work}/{name}.txt"
        said = run("build/airc", whole, module(name), FRAGMENT_TO=out, TARGETS=targets, UNORM8=1, SAMPLES=samples, ALLOW=allow, **({"TILE": 1} if tile else {}))
        return (out if said.returncode == 0 else None), said.stdout + said.stderr

    def draw(name, tile=0):
        """The program over the whole picture; `tiles` are then what it left"""
        path, said = program(name, tile)
        check(name + " translates", path is not None, said[-400:])
        if path is None:
            return False
        lines = [line.split() for line in open(path)]
        single = lines[0][1]
        code = b"".join(int(x[1], 16).to_bytes(8, "little") for x in lines if x[0] == "code") + bytes(8)
        words = []
        for kind, buffer, value in (map(int, x[1:]) for x in lines if x[0] == "uniform"):
            if kind not in (0, 5, 8, 22) or (kind == 22 and value not in WORDS):
                sys.exit(f"tiledata.py: {name} has a uniform of kind {kind}, which is not written here: {value}")
            words.append(value if kind == 0 else WORDS[value] if kind == 22 else BUFFER + value if kind == 5 else ASIDE)
        parts = {CODE: code, UNIFORMS: struct.pack(f"<{len(words) + 1}I", *words, 0), BUFFER: struct.pack("<4f", *K) + bytes(240), LENT: bytes(lent)}
        text = [f"pixels {W} {H} {CODE:x} {UNIFORMS:x} {single} 0", f"span {ASIDE:x} {max(64 * int(lines[0][4]), 1):x}"] # (what 16 processors put aside)
        text.append(f"stored lent {LENT:x} {len(lent):x}")
        for n, held in tiles.items():
            at = TILE + n * 0x100000
            parts[at] = bytes(held)
            text += [f"tile {n} {8 if n == 0 else 32} {at:x} {at + 0x80000:x}", f"stored t{n} {at + 0x80000:x} {len(held):x}", f"span {at + 0x80000:x} {len(held):x}"]
        for at, data in parts.items():
            text += [f"span {at:x} {len(data):x}", f"@{at:x} {data.hex()}"]
        job = f"{work}/{name}.job"
        open(job, "w").write("\n".join(sorted(text, key=lambda s: s[0] == "@")) + "\n")
        ran = run("build/qpu-run", "", job)
        check(name + " runs", ran.returncode == 0, ran.stdout + ran.stderr)
        for n in tiles if ran.returncode == 0 else ():
            tiles[n][:] = open(f"{job}.t{n}.raw", "rb").read()
        if ran.returncode == 0:
            lent[:] = open(f"{job}.lent.raw", "rb").read()
        return ran.returncode == 0

    def data(i):
        return bytes(tiles[7][16 * i:16 * i + 16] + tiles[6][16 * i:16 * i + 16])

    def compare(name, wanted):
        """`wanted`(x, y): the pixel's colour, or None, and its members as tuples"""
        off = {}
        for i in range(W * H):
            colour, albedo, depth, way, count, sign, light = wanted(i % W, i // W)
            got = data(i)
            members = {"albedo": ([v / 255 for v in got[:4]], albedo, 0.6 / 255), "depth": (struct.unpack_from("<f", got, 4), (depth,), 1e-5),
                       "way": (struct.unpack_from("<2e", got, 8), way, 0.01), "count": (struct.unpack_from("<H", got, 12), (count,), 0),
                       "sign": (struct.unpack_from("<h", got, 14), (sign,), 0), "light": (struct.unpack_from("<3f", got, 16), light, 1e-4),
                       "colour": (struct.unpack_from("<4f", tiles[0], 16 * i), colour, 1.01 / 255)}
            for member, (have, want, step) in members.items():
                if want is not None and any(abs(a - b) > step for a, b in zip(have, want)):
                    off.setdefault(member, f"{member} of pixel {i % W},{i // W} is {have}, not {want}")
        for member in ("albedo", "depth", "way", "count", "sign", "light", "colour"):
            check(f"{name}: {member}", member not in off, off.get(member, ""))

    # the tile's own data starts as nonsense, which begin() has to go over
    for n in (6, 7):
        tiles[n][:] = bytes((37 * k + n) & 255 for k in range(16 * W * H))
    tiles[0][:] = b"".join(struct.pack("<4f", (i % W) / 255, 0.2, 0.4, 0.6) for i in range(W * H))
    one = lambda x, y: ((x / 255, 0.2, 0.4, 0.6), (0, 0.2, 0.4, 1), x + 0.5, (x + 0.5, y + 0.5), 7, -7, (x + 0.5, y + 0.5, 1))

    def two(x, y):
        c, a, d, w, n, s, l = one(x, y)
        half = lambda p: tuple(v / 2 + k / 2 for v, k in zip(p, K))
        return half(c), half(a), max(d, (x + 0.5) * K[0]), (w[0] / 2 + K[0], w[1] / 2 + K[1]), n + 1, s - 3, (l[0] + x + 0.5, l[1] + y + 0.5, l[2] + 1)

    def three(x, y):
        c, a, d, w, n, s, l = two(x, y)
        return c, a, l[2], w, 2 * n, s, l

    def and_only(x, y):
        c, a, d, w, n, s, l = three(x, y)
        return c, a, (y + 0.5) * 3, w, x + 9, s, l

    def four(x, y):
        c, a, d, w, n, s, l = and_only(x, y)
        lit = [min(l[k] / 64 * a[k] + c[k] * K[k], 1) for k in range(3)] + [1 if x & 1 else c[3]]
        return lit, a, d, w, (x // TW * 1000 + y // TH * 100 + (y % TH) * TW + x % TW), s, l

    if draw("begin"):
        compare("begin", one)
    if draw("layer"):
        compare("layer", two)
    if draw("part"):
        compare("part", three)
    if draw("only"):
        compare("only", and_only)
    if draw("lit", 1):
        compare("lit", four)
    # a stack of numbers in the tile: three times, with a column given up
    for n in (6, 7):
        tiles[n][:] = bytes(16 * W * H)
    if all(draw("push") for _ in range(3)):
        good = all(struct.unpack("<I7f", data(i)) == ((0,) + (0.0,) * 7 if i % W % 5 == 4 else (3,) + (i // W + 0.5,) * 3 + (0.0,) * 4) for i in range(W * H))
        check("push: the stacks", good, repr(struct.unpack("<I7f", data(0))))
    # all 64 bytes, three times over: the last three draws' numbers depend on their order
    for n in (4, 5, 6, 7):
        tiles[n][:] = bytes(16 * W * H)
    if all(draw("full") for _ in range(3)):
        bad = ""
        for i in range(W * H):
            a = b = c = d = (0.0,) * 4
            step = (i % W + 0.5, i // W + 0.5, 1, 2)
            for _ in range(3):
                a, b, c, d = (tuple(x + y for x, y in zip(a, step)), tuple(x + y for x, y in zip(b, a)), tuple(x + y + 0.5 for x, y in zip(c, b)),
                              tuple(x + 2 * y for x, y in zip(d, c)))
            for n, want in ((7, a), (6, b), (5, c), (4, d)):
                got = struct.unpack_from("<4f", tiles[n], 16 * i)
                if got != want and not bad:
                    bad = f"target {n} of pixel {i % W},{i // W} is {got}, not {want}"
        check("full: 64 bytes", not bad, bad)
    # what the functions are told of the tiles, and the memory of each tile
    if draw("asks") and draw("answers", 1):
        bad = ""
        for i in range(W * H):
            x, y = i % W, i // W
            tile, place = y // TH * (W // TW) + x // TW, y % TH * TW + x % TW
            count = TH * sum(1 + k for k in range(TW))
            want = (x % TW, y % TH, TW, TH, tile, x * 100 + y, count, W * 1000000 + H * 10000 + W // TW * 100 + H // TH * 10)
            # (Metal has a vector of three words at a multiple of sixteen bytes: here from byte 32 on, in the third target)
            got = struct.unpack("<5I", data(i)[:20]) + struct.unpack_from("<3I", tiles[5], 16 * i)
            mine = struct.unpack_from("<I", lent, tile * EACH + 256 + 4 * place)[0]
            if (got != want or mine != place + TW * 100 + TH * 10000) and not bad:
                bad = f"pixel {x},{y} has {got} and left {mine}, not {want}"
        check("asks and answers: the tiles and their memory", not bad, bad)
    for name, tile in (("begin", 0), ("only", 0), ("lit", 1)):
        path, said = program(name, tile, allow=0)
        check(name + " is refused unless it is asked for", path is None and "in the tile (an image block)" in said, said[-300:])
    path, said = program("over")
    check("over is refused", path is None and "over the pass's colours" in said, said[-300:])
    for name, words in (("neighbour", "other pixels than its own"), ("together", "wait for each other"), ("own", "threadgroup memory")):
        path, said = program(name, 1)
        check(name + " is refused", path is None and words in said, said[-300:])
    path, said = program("lit", 1, samples=4)
    check("lit for four samples a pixel is refused", path is None and "four samples" in said, said[-300:])
    path, said = program("layer", targets=0x81)
    check("layer beside an attachment in its data's place is refused", path is None and "render targets" in said, said[-300:])
print(f"tiledata: {'FAILED: ' + ', '.join(wrong) if wrong else 'all as it has to be'}")
sys.exit(len(wrong) != 0)
