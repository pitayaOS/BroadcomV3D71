#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""planes.py <folder of jobs> <folder of this Mac's pictures> [--drawn] [-v]: colours of ten bits a channel from -0.75 to 1.25 (tools/scenes.m, planeScenes), without a
V3D: with their alpha in a picture of its own, beside them in 16 bits ("wide"), and without one ("narrow"). Each job has one draw over a whole picture that is there already. Its fragment program runs in build/qpu-run for every pixel, with a tile that holds
what the GPU would load; what it gives is stored here as the GPU would store it, or with --drawn a V3D has run the jobs and their pictures lie
beside them (tools/linux-gpu.sh), and it is compared with what this Mac's GPU
left in the same surface, and with what the numbers come to when nothing is rounded on the way. Ours are to be no more than one step from the exact ones, and
none without blending (a V3D, of two that are as near, the other: one channel of 12,288). An M4 rounds in its own way: its pictures are up to 2 steps from ours, and up to 5 where it blends light with sRGB's curve, whose steps
in the dark are the finest (2 to 5 in about one channel of 500; how it calculates there is not known), and up to 10 over a clear colour, which
its tile seems to hold finer than the format does."""
import array
import math
import os
import struct
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import drawjobs
import lists

SIDE, BYTES = 64, 16 * 64 * 64


def unrounded(v, curved):
    size = abs(v)
    v = math.copysign(size * 12.92 if size <= 0.0031308 else 1.055 * size ** (1 / 2.4) - 0.055, v) if curved else v
    return min(max(v * 510 + 384, 0), 1023)


def kept(v, curved):
    return round(unrounded(v, curved))


def light(step, curved):
    v = (step - 384) / 510
    size = abs(v)
    return math.copysign(size / 12.92 if size <= 0.04045 else ((size + 0.055) / 1.055) ** 2.4, v) if curved else v


def exact(way, own, under, curved, wide=False):
    """What a pixel comes to: the function's four numbers and those of the picture, without rounding"""
    if way in ("put", "red", "noalpha"):
        return own
    if way == "fetch":
        return [under[2], under[1] if own[1] > 0.5 else own[1], under[0] * under[3], 1 - under[3]]
    least, most = (light(0, True), light(1023, True)) if curved and wide else (-384 / 510, 639 / 510)
    own = [min(max(v, least), most) for v in own[:3]] + [min(max(own[3], 0), 1)]
    if way == "most":
        return [max(a, b) for a, b in zip(own, under)]
    first, second = {"over": (1, 1 - own[3]), "beside": (1, 1 - own[3]), "mix": (own[3], 1 - own[3]), "under": (1 - under[3], 1)}[way]
    return [a * first + b * second for a, b in zip(own[:3], under)] + [own[3] * (1 if way == "mix" else first) + under[3] * second]


def listed(job):
    """The scenes' list of colours, by how it begins"""
    for _, piece in job.pieces:
        for at in range(0, len(piece) - BYTES + 1, 4096):
            some = array.array("f", bytes(piece[at:at + 48]))
            if some[4] == 1 and some[8] == -0.75:
                return array.array("f", bytes(piece[at:at + BYTES]))
    raise drawjobs.Unknown("the list of colours is not in the job")


def cleared(job, path):
    """The words with which the GPU clears each render target: {number: up to 72 bits, the lowest first}"""
    at, end = (int(w, 16) for w in open(path).readline().split()[2:4])
    found = {}
    while at < end:
        length, names = drawjobs.TABLE[job.read(at, 1, "a command")[0]]
        data = job.read(at, length, "a command")
        if any(name and name.startswith("TILE_RENDERING_MODE_CFG_RENDER_TARGET") for name in names.values()) and data[1] & 7 in (2, 3):
            number, second = data[1] >> 3 & 7, data[1] & 7 == 3
            found[number] = found.get(number, 0) | (int.from_bytes(data[4:9], "little") << 32 if second else int.from_bytes(data[5:9], "little"))
        at += length
    return found


CLEAR = (0.3, -0.4, 1.2, 0.6)       # as planeScenes has it


def main():
    jobs, pictures = sys.argv[1:3]
    drawn_there = "--drawn" in sys.argv
    drawjobs.start()
    names, failed, all_apart = open(f"{jobs}/scenes.txt").read().split(), 0, 0
    pixels = range(SIDE * SIDE)
    for n, scene in enumerate(names):
        path = f"{jobs}/job-{n:03d}.txt"
        job = drawjobs.Job(path)
        found, _ = drawjobs.draws(job)
        stored = {w[1]: int(w[2], 16) for w in (line.split() for line in open(path) if line.startswith("stored colour"))}
        colour = 1 if "beside" in scene else 0
        way, curved, own = scene.split("-")[1], "curved" in scene, listed(job)
        kind = "wide" if scene.startswith("wide") else "narrow" if scene.startswith("narrow") else "planes"
        record = job.read(found[0]["record"][0], 32, "a shader record")
        word = lambda k: int.from_bytes(record[k:k + 4], "little")

        def steps(data, beside=None):
            """Each pixel's red, green, blue and alpha as the format has them (the alpha of 8 bits, or of ten, or nobody's two bits), and what else is there"""
            if kind == "wide":
                four = array.array("H", data)
                return [(four[4 * i + 2] >> 6, four[4 * i + 1] >> 6, four[4 * i] >> 6, four[4 * i + 3] >> 6) for i in pixels]
            words = array.array("I", data)
            return [(w >> 20 & 1023, w >> 10 & 1023, w & 1023, beside[i] if beside is not None else w >> 30) for i, w in enumerate(words)]

        raw = job.read(stored[f"colour{colour}"], (8 if kind == "wide" else 4) * SIDE * SIDE, "the colours")
        before = steps(raw, job.read(stored[f"colour{colour + 4}"], SIDE * SIDE, "the alphas") if kind == "planes" else None)
        if kind == "wide":
            four = array.array("H", raw)
            held = {colour: (116, array.array("I", [four[4 * i + k] for i in pixels for k in (2, 1, 0, 3)]))}
        else:
            top = array.array("I", raw)
            held = {colour: (16, array.array("f", [v for i, p in enumerate(before) for v in (p[0] / 1023, p[1] / 1023, p[2] / 1023, (top[i] >> 30) / 3)]))}
        if kind == "planes":
            held[colour + 4] = (8, array.array("f", [v for p in before for v in (p[3] / 255, 0, 0, 0)]))
        if colour == 1:
            held[0] = (8, array.array("f", bytes(BYTES)))
        if way == "clear":
            words_of = cleared(job, path)
            form = "<4H" if kind == "wide" else "<4e"
            held = {0: (held[0][0], array.array(held[0][1].typecode, [*struct.unpack(form, (words_of[0] & (1 << 64) - 1).to_bytes(8, "little"))] * (SIDE * SIDE)))}
            if kind == "planes":
                held[4] = (8, array.array("f", [(words_of[4] & 255) / 255, 0, 0, 0] * (SIDE * SIDE)))
        if drawn_there:
            files = [f"{path}.colour{c}.raw" for c in ((colour, colour + 4) if kind == "planes" else (colour,))]
            missing = [f for f in files if not os.path.exists(f)]
            if missing:
                print(f"planes: {scene} FAILED: not drawn, there is no {os.path.basename(missing[0])}")
                failed += 1
                continue
            data = [open(f, "rb").read() for f in files]
            got = steps(data[0][:len(raw)], data[1] if kind == "planes" else None)
            if kind == "wide":      # the lowest six bits are 0, as an M4 leaves them; but what the mask keeps is as it was, to the last bit
                now, then, masked = array.array("H", data[0][:len(raw)]), array.array("H", raw), (1, 2) if scene.endswith("red") else (3,) if scene.endswith("noalpha") else ()
                good = lambda at, k: now[at] == then[at] if k in masked else now[at] & 63 == 0
                got = [p if all(good(4 * i + (2, 1, 0, 3)[k], k) for k in range(4)) else (-9999,) * 4 for i, p in enumerate(got)]
        if not drawn_there:
            text, at = [], 0x7e000000
            for target, (bits, values) in held.items():
                text += [f"tile {target} {bits} {at:x} {at + 0x100000:x}", f"span {at:x} {BYTES:x}", f"@{at:x} {values.tobytes().hex()}",
                         f"span {at + 0x100000:x} {BYTES:x}", f"stored t{target} {at + 0x100000:x} {BYTES:x}"]
                at += 0x200000
            name = f"{jobs}/{scene}.txt"
            with open(name, "w") as f:
                f.write(f"pixels {SIDE} {SIDE} {word(8) & ~7:x} {word(12):x} {word(8) >> 1 & 1} 0\n" + "\n".join(job.text + text) + "\n")
            said = subprocess.run([drawjobs.RUN, "", name], capture_output=True, text=True)
            if said.returncode != 0:
                print(f"planes: {scene} FAILED: {(said.stderr + said.stdout).strip().splitlines()[0]}")
                failed += 1
                continue

        def whole(target, values):
            """What the GPU stores of a tile's pixels, in the format's steps. (Of 16 bits also whether the lowest six are 0, as an M4 leaves them)"""
            if kind == "wide":
                return [tuple(v >> 6 if v & 63 == 0 else -9999 for v in values[target][4 * i:4 * i + 4]) for i in pixels]
            last = (lambda i: round(values[target + 4][4 * i] * 255)) if kind == "planes" else lambda i: round(values[target][4 * i + 3] * 3)
            return [(*(round(values[target][4 * i + k] * 1023) for k in range(3)), last(i)) for i in pixels]

        if not drawn_there:
            got = whole(colour, {t: array.array(held[t][1].typecode, open(f"{name}.t{t}.raw", "rb").read()) for t in held})
        loaded = whole(0, {t: v for t, (_, v) in held.items()}) if way == "clear" else before
        beside = open(f"{pictures}/{scene}.colour{colour + 4}.raw", "rb").read() if kind == "planes" else None
        theirs = steps(open(f"{pictures}/{scene}.colour{colour}.raw", "rb").read(), beside)
        keeps = (1, 2) if scene.endswith("red") else (3,) if scene.endswith("noalpha") and kind != "narrow" else ()     # what the GPU's mask leaves as it was
        if kind == "wide" and 3 in keeps:       # an M4 has loaded and stored it, and leaves none beyond 0 and 1, which nobody can tell when it is read
            theirs = [(*t[:3], t[3] if 384 < t[3] < 894 else b[3]) for t, b in zip(theirs, before)]
        light_of, alpha_of = [light(k, curved) for k in range(1024)], {"planes": lambda a: a / 255, "wide": lambda a: min(max((a - 384) / 510, 0), 1), "narrow": lambda a: 1}[kind]
        alpha_kept = {"planes": lambda a: math.floor(min(max(a, 0), 1) * 255 + 0.5), "wide": lambda a: kept(min(max(a, 0), 1), False), "narrow": lambda a: 3}[kind]
        most, count, first, off, far = 0, 0, "", 0, ""
        bound = 2 if kind == "wide" else 639 / 510       # what an M4 reads of a tile
        for i in pixels:
            drawn = way != "clear" or (8 <= i % SIDE < 48 and 8 <= i // SIDE < 48)
            ours = got[i] if drawn_there else tuple(loaded[i][k] if k in keeps or not drawn else got[i][k] for k in range(4))
            apart = max(abs(x - y) for x, y in zip(ours, theirs[i]))
            under = [min(light_of[loaded[i][k]], bound) if way != "clear" or drawn else light_of[loaded[i][k]] for k in range(3)] + [alpha_of(loaded[i][3])]
            if way == "clear":
                under = [min(max(CLEAR[k], light(0, curved)), light(1023, curved)) for k in range(3)] + [CLEAR[3] if kind != "narrow" else 1]
                under = [min(light(kept(v, curved), curved), bound) for v in under[:3]] + under[3:] if drawn else under # what the tile holds
            come = exact("over" if way == "clear" else way, own[4 * i:4 * i + 4], under, curved, kind == "wide") if drawn else under
            come = [kept(v, curved) if k not in keeps else before[i][k] for k, v in enumerate(come[:3])] + [alpha_kept(come[3]) if 3 not in keeps else before[i][3]]
            if drawn_there and curved and way in ("put", "red", "noalpha"):     # of two steps that are as near, a V3D's own logarithm may find the other
                come = [o if k < 3 and k not in keeps and abs(o - unrounded(own[4 * i + k], True)) < 0.501 else c for k, (o, c) in enumerate(zip(ours, come))]
            away = max(abs(x - y) for x, y in zip(ours, come))
            if away > off:
                off, far = away, f"; farthest from exact at {i % SIDE} {i // SIDE}: {ours}, not {tuple(come)}"
            if apart > most and apart > 1:
                first = f"; farthest from this Mac's at {i % SIDE} {i // SIDE}: {ours}, not {theirs[i]}"
            most, count = max(most, apart), count + (apart != 0)
        blended = way in ("over", "beside", "mix", "under", "clear")
        bad = most > (10 if curved and way == "clear" else 5 if curved and blended else 2) or off > (way not in ("put", "red", "noalpha"))
        failed += bad
        all_apart += count
        if bad or "-v" in sys.argv:
            print(f"planes: {scene}{' FAILED' if bad else ''}: {count} of {SIDE * SIDE} pixels are not this Mac's, by {most} at most, and by {off} from the exact ones{first}{far if off > 1 else ''}")
    print(f"planes: {len(names) - failed} of {len(names)} pictures hold, {all_apart} pixels not quite this Mac's")
    return failed != 0


if __name__ == "__main__":
    sys.exit(main())
