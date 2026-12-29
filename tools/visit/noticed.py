#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""noticed.py [--break own|limits|beside|kinds|floats]: whether compare.py still notices a byte that is really wrong, and lets nothing count that means nothing. No GPU, no jobs, a second.

A made-up job writes a picture of 8 bits in lines, one of halves in UIF, one of 10 bits, floats, whole numbers and words of which nobody says what they are; and it leaves threadgroups' memory
behind. Then one thing at a time is another in what the GPU "left". --break spoils compare.py's rule of that name first: then this has to end with 1."""
import struct
import sys

import compare

BASE = 0x4000000
EDGE = """picture 4009000 c00 14 14 4 4 0 18 unorm8 4
numbers f16 4009c00 100
limits 2 0.002""".splitlines()  # a second job: 20 x 20 pixels in blocks of 8 x 8, of which it stores 24 x 24, and limits of its own
JOB = """own 4008000 4000 threadgroups' own
picture 4000000 1000 20 20 4 0 80 20 unorm8 4
picture 4001000 2000 20 20 8 4 0 20 f16 4
picture 4003000 1000 20 20 4 0 80 20 unorm1010102 4
numbers f32 4004000 400
numbers f16 4004400 100
numbers unorm8 4004500 100""".splitlines()
WRITTEN = [(0, 0x4000), (0x4000, 0x800), (0x8000, 0x1000)]  # and from 0x4800 to 0x8000 it writes nothing


def right():
    data = bytearray(0xc040)
    for k in range(0, 0x1000, 4):
        data[k:k + 4] = bytes((k & 127, k >> 5 & 127, 77, 255))
    for k in range(0x1000, 0x3000, 2):
        data[k:k + 2] = struct.pack("<e", (k & 0xff) / 256)
    for k in range(0x3000, 0x4000, 4):
        data[k:k + 4] = struct.pack("<I", 3 << 30 | 500 << 20 | 501 << 10 | k >> 2 & 511)
    for k in range(0x4000, 0x4400, 4):
        data[k:k + 4] = struct.pack("<f", 1000 if k == 0x4000 else (k & 0xff) / 7 + 1)
    for k in range(0x4400, 0x4500, 2):
        data[k:k + 2] = struct.pack("<e", 0.75)
    data[0x4500:0x4600] = b"\x80" * 0x100
    for k in range(0x4600, 0x4800, 4):
        data[k:k + 4] = struct.pack("<I", k * 77777)
    data[0x4010:0x4014] = struct.pack("<I", 0x7fc00000)
    for k in range(0x9c00, 0x9d00, 2):
        data[k:k + 2] = struct.pack("<e", 0.25)
    return data


def more(how, letter, by):
    """A number that is so much more"""
    def change(data, at):
        size = struct.calcsize(letter)
        data[at:at + size] = struct.pack("<" + letter, how(struct.unpack("<" + letter, data[at:at + size])[0], by))
    return change


def add(v, by):
    return v + by


def bits(letter, by):
    return more(add, letter, by)


def set_to(data):
    def change(whole, at):
        whole[at:at + len(data)] = data
    return change


TRIES = [
    ("nothing", 0, lambda data, at: None, "RIGHT"),
    ("a byte in threadgroups' memory", 0x8100, bits("B", 90), "RIGHT"),
    ("a byte of the picture by 1", 0x104, bits("B", 1), "NEARLY"),
    ("a byte of the picture by 2", 0x104, bits("B", 2), "WRONG"),
    ("one bit of the picture's last byte", 0xfff, bits("B", -128), "WRONG"),
    ("a half of the picture in UIF by its last place", 0x1204, bits("H", 1), "NEARLY"),
    ("a half of the picture in UIF by a tenth", 0x12f4, more(add, "e", 0.1), "WRONG"),
    ("a channel of 10 bits by 1", 0x3100, bits("I", 1 << 10), "NEARLY"),
    ("a channel of 10 bits by 2", 0x3100, bits("I", 2 << 10), "WRONG"),
    ("the alpha of 2 bits by 3", 0x3100, bits("I", -(3 << 30)), "WRONG"),
    ("a float by its last place", 0x4084, bits("I", 1), "NEARLY"),
    ("a float by a thousandth", 0x4084, more(add, "f", 0.01), "WRONG"),
    ("a float that is no number any more", 0x4084, set_to(struct.pack("<f", float("nan"))), "WRONG"),
    ("no number, said with other bits", 0x4010, set_to(b"\1\0\xc0\xff"), "RIGHT"),
    ("a half in a buffer by a tenth", 0x4410, more(add, "e", 0.1), "WRONG"),
    ("a byte that a program packed, by 1", 0x4510, bits("B", 1), "NEARLY"),
    ("a byte that a program packed, by 9", 0x4510, bits("B", 9), "WRONG"),
    ("a whole number by 1", 0x4704, bits("I", 1), "WRONG"),
    ("a byte by 1 where the job writes nothing", 0x5000, bits("B", 1), "WRONG"),
    ("a byte by 1 just before threadgroups' memory", 0x7fff, bits("B", 1), "WRONG"),
    ("that memory's last byte", 0xbfff, bits("B", 1), "RIGHT"),
    ("a byte by 1 just behind it", 0xc000, bits("B", 1), "WRONG"),
]
EDGES = [  # of the second job: each block of 8 x 8 has 256 bytes, four of them beside each other
    ("the rest of a block with pixels at the right edge", 0x9000 + 2 * 256 + 64, bits("B", 90), "RIGHT"),
    ("a pixel in that block by 90", 0x9000 + 2 * 256, bits("B", 90), "WRONG"),
    ("a pixel by 2, where 2 are allowed", 0x9000 + 2 * 256, bits("B", 2), "NEARLY"),
    ("a pixel by 3", 0x9000 + 2 * 256, bits("B", 3), "WRONG"),
    ("the block beyond, which has no pixel", 0x9000 + 3 * 256, bits("B", 1), "WRONG"),
    ("the rest of a block at the lower edge", 0x9000 + 8 * 256 + 128, bits("B", 90), "RIGHT"),
    ("a pixel by 1 that was the same before", 0x9000 + 10 * 256, bits("B", 1), "NEARLY"),
    ("a pixel by 90 that was the same before", 0x9000 + 10 * 256, bits("B", 90), "WRONG"),
    ("a half by 0.001, where 0.002 are allowed", 0x9c00, more(add, "e", 0.001), "NEARLY"),
    ("a half by 0.01", 0x9c00, more(add, "e", 0.01), "WRONG"),
]


def broken(what):
    if what == "own":
        kept = compare.differences
        compare.differences = lambda notes, address, a, b, apart: (setattr(notes, "own", []), kept(notes, address, a, b, apart))[1]
    elif what == "limits":
        compare.STEPS = {"unorm": 255}
        compare.PLACES = {"f32": 1 << 31, "f16": 1 << 15}
    elif what == "beside":
        kept = compare.Notes.__init__
        compare.Notes.__init__ = lambda self, lines: (kept(self, lines), self.own.append((BASE + 0x4800, 0x3800)))[0]
    elif what == "kinds":
        compare.Notes.what = lambda self, address: ("unorm8", address, 1, 1, None)
    elif what == "floats":
        compare.PLACES = {"f32": 0, "f16": 0}
        compare.PART = {"f32": 0, "f16": 0}
    else:
        sys.exit(__doc__)


def main():
    if sys.argv[1:2] == ["--break"]:
        broken(sys.argv[2])
    bad = 0
    lines = JOB + ["right %x %s" % (BASE + a, bytes(n).hex()) for a, n in WRITTEN]
    edge = EDGE + ["right %x %s" % (BASE + 0x9000 + 256 * k, bytes(256).hex()) for k in (0, 1, 2, 4, 5, 6, 8, 9)] + ["right %x %s" % (BASE + 0x9c00, bytes(0x100).hex())]  # (block 10 was so before)
    for job, tries in ((lines, TRIES), (edge, EDGES)):
        for what, at, change, verdict in tries:
            should = right()
            got = bytearray(should)
            change(got, at)
            apart = compare.Apart(compare.Notes(job), lambda a, n: bytes(should[a - BASE:a - BASE + n]))
            compare.differences(apart.notes, BASE, bytes(should), bytes(got), apart)
            if apart.verdict() != verdict:
                bad += 1
                print("noticed.py: FAILED: %s: %s, and it is %s. %s" % (what, apart.verdict(), verdict, "; ".join(apart.says())))
    # a pixel's place, of one in a UIF picture: block 5 (the fifth of the first column of four: x from 8, y from 4), utile 3 (below, right), its last pixel
    place = compare.Notes(lines).pictures[1].place(BASE + 0x1000 + 5 * 256 + 3 * 64 + 56)
    if place != (15, 7):
        bad += 1
        print("noticed.py: FAILED: the pixel is said to be at %s" % (place,))
    print("noticed.py: %d of %d" % (len(TRIES) + len(EDGES) + 1 - bad, len(TRIES) + len(EDGES) + 1))
    return 1 if bad else 0


sys.exit(main())
