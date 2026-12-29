#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""compare.py [-v] [--png] [--known <list>] <folder of this Mac's pictures> <folder of ours> [<picture>...]: compares what tools/soft/pictures.m wrote with the two GPUs.

A picture (.raw) is 128 x 128 pixels of four 32-bit floats. It is alike if no channel of a pixel is apart by more than NEAR (3 of 255, and of its own size if that is above 1), but for the edges of shapes, which every
GPU counts by its own corners: those are pixels whose colour lies between the colours around that place in the other picture, for each of the two pictures, and at most MOST (1 of 100)
of all. One to three pixels more may have a colour that is much like that of one beside them (a quarter apart at most) in this Mac's picture (a corner that one GPU draws and the other does not), if this Mac's own colour there is as well. (Without the first half of that a wrong minimum of a whole picture would pass, which fills one column. Asked of our picture alone, a result of one pixel would pass that is not
there at all, as CIAreaAverage's: nothing lies between the pixel and what is around it.) A picture of one colour alone says little, so that is told.
Numbers (.numbers) are as many floats, which have to be the same, but for the last two in 100,000.

What our run said belongs to it: <folder of ours>/log.txt has a line "picture <name>" before each. A picture whose job was not done, or from which the driver left something out, is wrong
whatever it looks like.

A known difference has a line in the list, "<picture> <how many pixels, or numbers> <why>", and is told but counts for nothing, as long as no more are apart than it says (any: whatever it
is, for a picture that is not made at all, or from which the driver leaves something out); a line whose picture is alike now is told too, to be taken out.
-v: a line for the pictures that are alike as well. --png: both beside each other, and where they differ, as <ours>/<name>.png, for those that are not alike (with -v for all)."""
import argparse
import array
import os
import re
import struct
import sys
import zlib

SIDE, NEAR, MOST = 128, 3 / 255, 0.01
SAID = re.compile(r"soft: job \d+, .*: (?!done)|left out|no programs? |not written|has no pipeline|no render pass|failed assertion|Terminating app|unrecognized selector|WITHOUT")


def png(path, a, b, apart):
    byte = lambda v: 0 if v != v else int(min(max(v, 0), 1) * 255 + 0.5)
    rows = []
    for y in range(SIDE):
        row = bytearray(b"\0")
        for side in (a, b):
            for x in range(SIDE):
                row += bytes(byte(v) for v in side[4 * (y * SIDE + x):4 * (y * SIDE + x) + 3])
        for x in range(SIDE):
            row += bytes([byte(apart[y * SIDE + x] * 8)] * 3)
        rows.append(bytes(row))
    part = lambda name, data: struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">2I5B", 3 * SIDE, SIDE, 8, 2, 0, 0, 0)) + part(b"IDAT", zlib.compress(b"".join(rows))) + part(b"IEND", b""))


def said(path):
    """By picture: the lines of our run's log that say that something was not done, each kind once, and what the picture ended with"""
    all_, now, ends = {}, "", {}
    for line in open(path, errors="replace") if os.path.exists(path) else ():
        line = line.rstrip("\n")
        if m := re.match(r"picture (\S+?)(?:: (.*))?$", line):
            now = m[1]
            if m[2]:
                ends[now] = m[2]
        elif m := re.match(r"(\S+): (took too long|ended the program)$", line):
            ends[m[1]] = m[2]
        elif now and SAID.search(line):
            short = re.sub(r"soft: job \d+, ", "", re.sub(r"0x[0-9a-f]{6,}|\bat [0-9a-f]{5,}", "<address>", line)).replace("BroadcomV3D71Device: ", "")
            all_.setdefault(now, {}).setdefault(short[:300], 0)
            all_[now][short[:300]] += 1
    return all_, ends


def unlike(a, b):
    """The distance of each pixel, which of them are too far, and which of those are no edges"""
    apart = [max(abs(x - y) / max(1, abs(x)) if x == x and y == y and x != y else (0 if x == y or (x != x and y != y) else 9) for x, y in zip(a[i:i + 4], b[i:i + 4])) for i in range(0, len(a), 4)]
    far = [i for i, d in enumerate(apart) if d > NEAR]
    strange = []
    for i in far:
        x0, y0 = i % SIDE, i // SIDE
        around = [4 * (y * SIDE + x) for y in range(max(y0 - 1, 0), min(y0 + 2, SIDE)) for x in range(max(x0 - 1, 0), min(x0 + 2, SIDE))]
        between = lambda one, other: all(min(other[p + k] for p in around) - NEAR * max(1, abs(a[4 * i + k])) <= one[4 * i + k] <= max(other[p + k] for p in around) + NEAR * max(1, abs(a[4 * i + k])) for k in range(4))
        if not between(b, a) or not between(a, b):
            strange.append(i)
    if len(strange) <= 3:
        def beside(one, i):
            x0, y0 = i % SIDE, i // SIDE
            others = [4 * (y * SIDE + x) for y in range(max(y0 - 1, 0), min(y0 + 2, SIDE)) for x in range(max(x0 - 1, 0), min(x0 + 2, SIDE)) if (x, y) != (x0, y0)]
            return any(all(abs(one[4 * i + k] - a[p + k]) <= 0.25 * max(1, abs(a[p + k])) for k in range(4)) for p in others)
        strange = [i for i in strange if not beside(a, i) or not beside(b, i)]
    return apart, far, strange


def judged(name, here, ours, args):
    """What is to be said of a picture, and whether it is alike"""
    kind = next((k for k in (".raw", ".numbers") if os.path.exists(os.path.join(here, name + k))), None)
    if kind is None:
        return ("neither GPU has a picture", name.startswith(("ci-", "mps-"))) if not os.path.exists(os.path.join(ours, name + ".raw")) else ("only ours has a picture", False)
    if not os.path.exists(os.path.join(ours, name + kind)):
        return "no picture of ours", False
    a, b = (array.array("f", open(os.path.join(folder, name + kind), "rb").read()) for folder in (here, ours))
    if kind == ".numbers":
        if len(a) != len(b):
            return f"{len(b)} numbers, not {len(a)}", False
        wrong = [i for i, (x, y) in enumerate(zip(a, b)) if not (x == y or abs(x - y) <= 2e-5 * max(abs(x), abs(y)))]
        return (f"{len(wrong)} of {sum(1 for x in a if x)} numbers are not the same; the first is number {wrong[0]}: {b[wrong[0]]:g}, not {a[wrong[0]]:g}", False) if wrong else (f"the same {sum(1 for x in a if x)} numbers", True)
    apart, far, strange = unlike(a, b)
    alike = len(far) <= MOST * len(apart) and not strange
    first = strange or far
    text = f"{len(far)} of {len(apart)} pixels apart by more than 3 of 255, at most {max(apart) * 255:.1f}, in the middle {sum(apart) / len(apart) * 255:.2f}"
    if len(set(zip(*[iter(a)] * 4))) == 1:
        text += " (one colour everywhere)"
    if strange:
        text += f", {len(strange)} of them unlike all around them"
    if first:
        text += f"; first at {first[0] % SIDE} {first[0] // SIDE}: {[round(v, 3) for v in b[4 * first[0]:4 * first[0] + 4]]}, not {[round(v, 3) for v in a[4 * first[0]:4 * first[0] + 4]]}"
    if args.png and (args.v or not alike):
        png(os.path.join(ours, name + ".png"), a, b, apart)
    return text, alike


def main():
    p = argparse.ArgumentParser(usage=__doc__)
    p.add_argument("-v", action="store_true")
    p.add_argument("--png", action="store_true")
    p.add_argument("--known", default="")
    p.add_argument("here"), p.add_argument("ours"), p.add_argument("names", nargs="*")
    args = p.parse_args()
    names = args.names or sorted(os.path.splitext(f)[0] for f in os.listdir(args.here) if f.endswith((".raw", ".numbers")))
    known = {name: (float("inf") if most == "any" else -1 if most == "refused" else int(most), why.strip()) for name, most, why in (line.split(None, 2) for line in open(args.known) if line.strip() and not line.startswith("#"))} if args.known else {}
    log, ends = said(os.path.join(args.ours, "log.txt"))
    count = {"alike": 0, "FAILED": 0, "known": 0, "none": 0}
    for name in names:
        text, alike = judged(name.replace(":", "-"), args.here, args.ours, args)
        not_done = log.get(name, {})
        if not alike and not ends.get(name, "made").startswith("made"):
            text += f"; ours {ends[name]}"
        if not text.startswith("neither"): # (what a framework refuses with both GPUs is no fault)
            alike &= not not_done
        most, why = known.get(name, (-1, ""))
        apart = int(m[1]) if (m := re.match(r"(\d+) of \d+ ", text)) else float("inf")
        # (a known difference of some pixels says nothing about a draw that was left out: only "any" has that)
        whole = most == float("inf") or not any("WITHOUT" not in line for line in not_done)
        verdict = "alike" if alike else "known" if apart <= most and whole else "FAILED"
        count["none" if alike and text.startswith("neither") else verdict] += 1
        if verdict != "alike" or args.v:
            print(f"{name}: {verdict}: {text}")
        if verdict != "alike":
            for line, times in not_done.items():
                print(f"    {times} times: {line}")
        if verdict == "known":
            print(f"    {why}")
        if alike and why:
            print(f"{name}: is alike now: take it out of {args.known}")
    print(f"pictures: {count['alike']} of {len(names)} alike" + "".join(f", {n} {what}" for n, what in ((count["none"], "that neither GPU makes"), (count["known"], "known to differ"), (count["FAILED"], "FAILED")) if n))
    sys.exit(count["FAILED"] != 0)


if __name__ == "__main__":
    main()
