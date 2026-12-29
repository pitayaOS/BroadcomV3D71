# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""compare.py: what a V3D left in memory against what it should have left, each number as what it is. For visit-linux.py and again.py; Python 3 and nothing else.

A job's file says what is in the memory that the job writes ("picture" and "numbers", from the V3D in software, see softgpu_told()) and which memory means nothing after it ("own"). Here a
byte is a step of 1/255, a half is a half, and a word of which nobody knows what it is has to be the same bit for bit. Nothing is left out but "own" memory: a byte that differs is counted
even if the job should not have written it at all ("beside"), and no difference beside is ever a small one.

The words for a job:  RIGHT   not a bit differs, but in "own" memory
                      NEARLY  every difference is as small as LIMITS says: rounding
                      WRONG   anything else, be it one byte
What is left of a block of 256 bytes at the edge of a picture in blocks counts for nothing if the picture has a pixel in that block: a V3D 7.1.10 stores whole blocks there (28 December 2026: 124 jobs, none
beyond such a block). A job whose passes blend over each other may say its own limits: "limits <steps of 8 bits> <difference of a half>"."""
import bisect
import math
import struct

# LIMITS: the most that rounding may make. Steps of a format's own numbers; and of floats: last places, or a part of the largest number in the same picture or buffer (a sum of large numbers that
# comes out near 0 has the large ones' errors). 128 last places of 32 bits are a 500th of a step of 8 bits: of 281 jobs on V3D 7.1.10 the most that PART did not cover was 70, in two pixels of CICrystallize
STEPS = {"unorm": 1, "snorm": 1, "curved": 1}
PLACES = {"f32": 128, "f16": 2}
PART = {"f32": 2.0 ** -20, "f16": 2.0 ** -11}
PACKED = {"unorm565": ((0, 5), (5, 6), (11, 5)), "unorm4444": ((0, 4), (4, 4), (8, 4), (12, 4)), "unorm5551": ((0, 5), (5, 5), (10, 5), (15, 1)), "unorm1555": ((0, 1), (1, 5), (6, 5), (11, 5)),
          "unorm1010102": ((0, 10), (10, 10), (20, 10), (30, 2)), "uint1010102": ((0, 10), (10, 10), (20, 10), (30, 2)), "float111110": ((0, 11), (11, 11), (22, 10))}


class Picture:
    def __init__(self, words):
        self.address, self.bytes, self.width, self.height, self.pixel, self.tiling, self.line, self.lines = (int(w, 16) for w in words[1:9])
        self.kind, self.channels, self.of = words[9], int(words[10]), None

    def place(self, address):
        """Which pixel this is; None if it is padding"""
        at, size = address - self.address, self.pixel
        if self.tiling == 0:
            x, y = at % self.line // size, at // self.line
        else:
            if self.of is None:
                self.of = self.turned()
            x, y = self.of.get(at // size, (self.width, 0))
        return (x, y) if x < self.width and y < self.height else None

    def is_rest(self, address):
        """Whether it is the rest of a block of 256 bytes that has a pixel of the picture"""
        if self.tiling < 2 or self.place(address) is not None:
            return False
        first = (address - self.address) // 256 * 256
        return any(self.place(self.address + at) is not None for at in range(first, first + 256, self.pixel))

    def turned(self):
        """Each pixel's place in memory, the other way round. The tilings are those of BroadcomV3D71Tiling.h"""
        size, of = self.pixel, {}
        wide, high = 8 if size <= 2 else 4 if size <= 8 else 2, 8 if size == 1 else 4 if size <= 4 else 2
        for y in range(self.height):
            for x in range(self.width):
                u, v = x // wide, y // high
                if self.tiling == 1:
                    at = 64 * (u + v)
                else:
                    a, b = u // 2, v // 2
                    if self.tiling <= 3:
                        at = 256 * (b * (self.tiling - 1) + a)
                    else:
                        if self.tiling == 5 and a // 4 & 1:
                            b ^= 16
                        at = 256 * (a // 4 * (self.lines // (2 * high)) * 4 + a % 4 + b * 4)
                    at += (u & 1) * 64 + (v & 1) * 128
                of[(at + (y % high) * wide * size + x % wide * size) // size] = (x, y)
        return of


class Notes:
    """What a job's file says of its memory"""

    def __init__(self, lines):
        self.own, self.pictures, self.numbers, self.writes = [], [], [], set()
        self.steps, self.halves = 1, 0.0
        for line in lines:
            w = line[:200].split()
            if not w:
                continue
            if w[0] == "own":
                self.own.append((int(w[1], 16), int(w[2], 16)))
            elif w[0] == "limits":
                self.steps, self.halves = int(w[1]), float(w[2])
            elif w[0] == "picture":
                self.pictures.append(Picture(w))
            elif w[0] == "numbers":
                self.numbers.append((int(w[2], 16), int(w[3], 16), w[1]))
            elif w[0] == "right":
                a = int(w[1], 16)
                self.writes.update(range(a // 64, (a + len(line.split()[2]) // 2 + 63) // 64))
        self.numbers.sort()
        self.first = [n[0] for n in self.numbers]
        self.large = {}

    def what(self, address):
        """(kind, where its picture or stretch begins, its bytes, bytes of an element, the picture)"""
        for p in reversed(self.pictures):  # (what is written last is what is there)
            if p.address <= address < p.address + p.bytes:
                return p.kind, p.address, p.bytes, p.pixel, p
        k = bisect.bisect_right(self.first, address) - 1
        if k >= 0 and address < self.numbers[k][0] + self.numbers[k][1]:
            a, n, kind = self.numbers[k]
            return kind, a, n, {"f32": 4, "f16": 2, "unorm8": 1}.get(kind, 4), None
        return "bits", address & ~3, 4, 4, None


def last_places(a, b, bits):
    """How many floats lie between two of them, from their bits"""
    top = 1 << bits - 1
    a, b = (top - x if x & top else x for x in (a, b))
    return abs(a - b)


def largest(data, letter):
    size = struct.calcsize(letter)
    return max((abs(v) for v in struct.unpack("<%d%s" % (len(data) // size, letter), data[:len(data) // size * size]) if math.isfinite(v)), default=0.0)


class Apart:
    """The differences of one job"""

    def __init__(self, notes, right_at):
        """right_at(address, bytes): the right bytes there"""
        self.notes, self.right_at = notes, right_at
        self.numbers, self.large, self.beside, self.pixels = 0, 0, 0, {}  # how many differ; how many by more than rounding; how many where nothing should be written; pixels of pictures
        self.kinds, self.first, self.seen = {}, [], set()

    def line(self, address, right, got):
        """64 bytes that are not the same"""
        n = self.notes
        for k in range(0, 64, 4):
            a = address + k
            if right[k:k + 4] == got[k:k + 4]:
                continue
            kind, start, size, each, picture = n.what(a)
            begin = start + (a - start) // each * each
            while begin < a + 4:  # (a pixel of 16 bytes begins before the word, one of 1 byte four times in it)
                if (begin, kind) not in self.seen:
                    self.seen.add((begin, kind))
                    lo = max(begin, address)
                    hi = min(begin + each, address + 64)
                    r, g = right[lo - address:hi - address], got[lo - address:hi - address]
                    if r != g:
                        self.element(lo, kind, start, size, each, picture, r, g)
                begin += each

    def note(self, kind, address, small, much, says, picture):
        # (a job that draws again what is there already has no "right" for it: a pixel of its own pictures is written all the same)
        beside = address // 64 not in self.notes.writes and not (picture and picture.place(address))
        k = self.kinds.setdefault(kind, [0, 0, 0.0, ""])
        k[0] += 1
        self.numbers += 1
        self.beside += beside
        if not small or beside:
            k[1] += 1
            self.large += 1
            if len(self.first) < 6:
                self.first.append((address, says, kind, picture.place(address) if picture else None))
        if much > k[2] or k[3] == "":
            k[2], k[3] = much, says
        if picture:
            at = picture.place(address)
            box = self.pixels.setdefault(picture.address, [picture, set(), set()])
            box[1].add(at)
            if not small:
                box[2].add(at)

    def element(self, address, kind, start, size, each, picture, r, g):
        """One pixel or number that differs"""
        if picture and picture.is_rest(address):
            return
        if kind in PACKED:
            a, b = int.from_bytes(r, "little"), int.from_bytes(g, "little")
            steps = [abs((a >> at & (1 << n) - 1) - (b >> at & (1 << n) - 1)) for at, n in PACKED[kind]]
            most = max(steps)
            return self.note(kind, address, most <= (0 if kind[0] == "u" and kind[1] == "i" else 1), most, "by %d steps" % most, picture)
        name = kind.rstrip("0123456789")
        bits = int(kind[len(name):] or 0)
        if picture and name == "f":
            pass
        elif kind == "bits" or name not in ("f", "unorm", "snorm", "curved", "uint", "sint") or bits == 0:
            return self.note(kind, address, False, 1, "%s and not %s" % (g.hex(), r.hex()), picture)
        step = bits // 8
        for k in range(0, len(r), step):
            p, q = r[k:k + step], g[k:k + step]
            if p == q:
                continue
            a, b = int.from_bytes(p, "little"), int.from_bytes(q, "little")
            if name == "f":
                letter = "f" if bits == 32 else "e"
                x, y = struct.unpack("<" + letter, p)[0], struct.unpack("<" + letter, q)[0]
                if x != x and y != y:
                    continue  # (neither is a number: its bits say nothing)
                if not (math.isfinite(x) and math.isfinite(y)):
                    self.note(kind, address + k, False, math.inf, "%r and not %r" % (y, x), picture)
                    continue
                if start not in self.notes.large:
                    self.notes.large[start] = largest(self.right_at(start, size), letter)
                much, places = abs(x - y), last_places(a, b, bits)
                small = places <= PLACES[kind] or much <= PART[kind] * self.notes.large[start] or (kind == "f16" and much <= self.notes.halves)
                self.note(kind, address + k, small, much, ("%.9g and not %.9g" if bits == 32 else "%.5g and not %.5g") % (y, x), picture)
            else:
                if name in ("snorm", "sint"):
                    a, b = ((v ^ 1 << bits - 1) - (1 << bits - 1) for v in (a, b))
                self.note(kind, address + k, abs(a - b) <= (self.notes.steps if kind == "unorm8" else STEPS.get(name, 0)), abs(a - b), "by %d steps" % abs(a - b), picture)

    def verdict(self):
        return "RIGHT" if self.numbers == 0 else "NEARLY" if self.large == 0 else "WRONG"

    def says(self):
        """In a few words, for people"""
        text = ["%d numbers of %s differ, %d by more than rounding; the most: %s" % (n, kind, big, says) for kind, (n, big, _, says) in self.kinds.items()]
        for picture, all_, big in self.pixels.values():
            inside, large = [p for p in all_ if p], [p for p in big if p]
            say = "%d of %d pixels of the picture at 0x%x (%d x %d, %s)" % (len(inside), picture.width * picture.height, picture.address, picture.width, picture.height, picture.kind)
            if large:
                xs, ys = [p[0] for p in large], [p[1] for p in large]
                say += ", %d by more than rounding, in columns %d to %d of rows %d to %d" % (len(large), min(xs), max(xs), min(ys), max(ys))
            if None in all_:
                say += ", and its padding"
            text.append(say)
        if self.beside:
            text.append("%d WHERE IT SHOULD WRITE NOTHING" % self.beside)
        for address, says, kind, at in self.first[:3]:
            text.append("0x%x%s: %s (%s)" % (address, " = pixel %d, %d" % at if at else "", says, kind))
        return text


def differences(notes, address, right, got, apart):
    """A span of memory, both ways: `right` and `got` from this address on. What is "own" is taken for right"""
    for a, n in notes.own:
        lo, hi = max(a, address), min(a + n, address + len(right))
        if lo < hi:
            got = got[:lo - address] + right[lo - address:hi - address] + got[hi - address:]
    if right == got:
        return []
    lines = [k for k in range(0, len(right), 64) if right[k:k + 64] != got[k:k + 64]]
    for k in lines:
        apart.line(address + k, right[k:k + 64], got[k:k + 64])
    return [(address + k, got[k:k + 64]) for k in lines]
