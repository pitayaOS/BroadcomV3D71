#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
"""holds.py <file>...: what is in a texture that a told picture wrote out (BroadcomV3D71Told.h, "holds="): holds-<process>-<picture>-<name>-<width>x<height>-<format>.raw, its pixels row after row.
Which columns and rows are bit for bit as the one before them, also but for the sign of a nought; where they are not, by how many steps of a number at most; and each row's longest stretch of like pixels.
holds.py check <log> <notes>: for tools/holds.sh: whether a program's lines and files say what the texture had, worked out here once more, from what the test put into it."""
import array, os, re, sys

NUMBERS = {25: (2, 1), 65: (2, 2), 115: (2, 4), 55: (4, 1), 105: (4, 2), 125: (4, 4)}  # Metal's formats of floats: bytes of a number, numbers of a pixel

class Texture:
    def __init__(self, data, width, height, form):
        self.size, self.count = NUMBERS[form]; self.width, self.height, self.form, self.data = width, height, form, data
        if len(data) != width * height * self.size * self.count: sys.exit(f"holds: {len(data)} bytes, and {width} x {height} of format {form} are {width * height * self.size * self.count}")
        numbers = array.array("H" if self.size == 2 else "I", data); nought = 1 << (8 * self.size - 1); line = width * self.count
        self.bits = [[tuple(numbers[y * line + x:y * line + x + self.count]) for x in range(0, line, self.count)] for y in range(height)]
        self.values = [[tuple(0 if v == nought else v for v in p) for p in row] for row in self.bits]

    def runs(self, rows, across):
        """which columns (or rows) are as the one before them, as the driver says it"""
        if across:
            unlike = set()
            for row in rows: unlike.update(x for x in range(1, self.width) if row[x] != row[x - 1])
            count = self.width
        else: unlike, count = {y for y in range(1, self.height) if rows[y] != rows[y - 1]}, self.height
        edges = [0] + sorted(unlike) + [count]; runs = [(a, b - 1) for a, b in zip(edges, edges[1:]) if b - a >= 8]
        return f"{count - 1 - len(unlike)} of {count - 1}" + (": " + ", ".join(f"{a}-{b}" for a, b in runs[:12]) if runs else "") + (f", and {len(runs) - 12} more" if len(runs) > 12 else "")

    @staticmethod
    def stretch(row, first, end):
        best, at = (first, first), first
        for x in range(first + 1, end + 1):
            if x == end or row[x] != row[x - 1]:
                if x - 1 - at > best[1] - best[0]: best = (at, x - 1)
                at = x
        return best

    def rows(self):
        said = []
        for y in range(self.height):
            a, b = self.stretch(self.values[y], 0, self.width); c, d = self.stretch(self.bits[y], a, b + 1); row = self.bits[y]
            numbers = ",".join(f"{row[a][k]:0{2 * self.size}x}" + ("s" if any(row[x][k] != row[a][k] for x in range(a, b + 1)) else "") for k in range(self.count))
            said.append(f"{a}-{b} {numbers}" + (f" (bits {c}-{d})" if (c, d) != (a, b) else ""))
        out, first = [], 0
        for y in range(1, self.height + 1):
            if y == self.height or said[y] != said[first]: out.append(f"{first}{'' if y - 1 == first else f'-{y - 1}'}: {said[first]}"); first = y
        return out

    def facts(self):
        return {**{f"{w}s": f"bit for bit {self.runs(self.bits, w == 'column')}; but for the sign of a nought {self.runs(self.values, w == 'column')}" for w in ("column", "row")}, "rows of it": "; ".join(self.rows())}

    def steps(self):
        """of neighbouring columns that differ: for each, the most that one of its numbers is away from the one beside it, in steps of the number"""
        def place(v): return -(v & (1 << 8 * self.size - 1) - 1) if v >> 8 * self.size - 1 else v
        most = [0] * self.width
        for row in self.bits:
            for x in range(1, self.width):
                if row[x] != row[x - 1]: most[x] = max(most[x], max(abs(place(a) - place(b)) for a, b in zip(row[x], row[x - 1])))
        return most

def read(path):
    m = re.search(r"holds-(\d+)-(\d+)-(T\d+)-(\d+)x(\d+)-(\d+)\.raw$", os.path.basename(path))
    if m is None: sys.exit(f"holds: {path}: its name does not say how large it is")
    return m[3], Texture(open(path, "rb").read(), int(m[4]), int(m[5]), int(m[6]))

def tell(path):
    name, t = read(path); f = t.facts(); print(f"{name}: {t.width} x {t.height}, format {t.form}, {os.path.basename(path)}")
    for w in ("columns", "rows"): print(f"  {w} as the one before them: {f[w]}")
    most = t.steps(); small = [x for x in range(1, t.width) if most[x] <= 1]; edges = [0] + [x for x in range(1, t.width) if most[x] > 1] + [t.width]
    runs = [(a, b - 1) for a, b in zip(edges, edges[1:]) if b - a >= 64]
    print(f"  columns that are no more than one step of a number from the one before them: {len(small)} of {t.width - 1}" + ("; runs of 64 and more: " + ", ".join(f"{a}-{b}" for a, b in runs) if runs else ""))
    for r in t.rows(): print("   ", r)

def pictures(log):
    """the lines of each told picture, those that were cut in pieces whole again"""
    out = {}
    for line in open(log, errors="replace"):
        m = re.search(r"v3dpicture (\d+)\.(\d+) (.*)", line)
        if m is None: continue
        lines = out.setdefault(int(m[1]), [])
        if int(m[2]) != len(lines): print(f"holds: WRONG: picture {m[1]}: line {m[2]} where {len(lines)} was to come"); sys.exit(1)
        lines.append(m[3])
    for n, lines in out.items():
        whole = []
        for l in lines:
            if l.startswith("  ..."): whole[-1] += l[5:]
            else: whole.append(l)
        out[n] = whole
    return out

def check(log, notes):
    """a line of the notes: <picture> <what> <...>: "holds <width> <height> <format> <file with what was put into it>", "old ...": the same of a copy that is older than the texture, "not <why>" for each that is to be refused, "nothing": told without any of this"""
    wrong, told, all_ = 0, pictures(log), {}
    for line in open(notes):
        n, what, *rest = line.split(None, 2); all_.setdefault(int(n), []).append((what, rest[0].strip() if rest else ""))
    def bad(n, text):
        nonlocal wrong; wrong += 1
        if wrong <= 12: print(f"holds: picture {n}: WRONG: {text[:600]}")
    if sorted(told) != sorted(all_): bad(0, f"told are the pictures {sorted(told)}, and asked for were {sorted(all_)}")
    textures = 0
    for n in sorted(set(told) & set(all_)):
        lines = told[n]
        if not lines[0].startswith("BEGIN") or lines[-1] != "END": bad(n, f"it begins with {lines[0][:60]!r} and ends with {lines[-1][:60]!r}")
        holds = [l for l in lines if re.match(r"T\d+ holds", l)]; names = list(dict.fromkeys(l.split()[0] for l in holds)); wanted = [w for w in all_[n] if w[0] != "nothing"]
        if len(names) != len(wanted): bad(n, f"{len(names)} textures are told, and that was to be {len(wanted)}: {[h[:110] for h in holds]}"); continue
        for what, rest in wanted:
            if what == "not":
                if not any(l.endswith(f"not told, as {rest}") for l in holds): bad(n, f"no line says that one is not told, as {rest}: {[h[:110] for h in holds]}")
                continue
            width, height, form, path = rest.split(); want = open(path, "rb").read(); own = [name for name in names if any(l.startswith(f"{name} holds: {width} x {height}, format {form},") for l in holds)]
            if len(own) != 1: bad(n, f"{width} x {height}, format {form}: {len(own)} are told"); continue
            mine = [l for l in holds if l.startswith(own[0] + " ")]; head, t = mine[0], Texture(want, int(width), int(height), int(form)); facts = t.facts(); textures += 1
            if f", which is {'OLDER than the texture' if what == 'old' else 'as the texture is'}; taken in " not in head: bad(n, f"its copy is said to be {'as the texture' if what == 'old' else 'another'}: {head}")
            m = re.search(r"ALL ITS PIXELS, row after row: (.*)$", head)
            if m is None: bad(n, f"no file: {head}"); continue
            got = open(m[1], "rb").read()
            if got != want: bad(n, f"{len(got)} bytes in the file, {sum(a != b for a, b in zip(got, want))} of them others")
            if read(m[1])[1].form != t.form: bad(n, "the file's name says another format")
            for w, every in (("columns", "row"), ("rows", "column")):
                line = f"{own[0]} holds: {w} that are as the one before them in every {every}: {facts[w]}"
                if line not in mine: bad(n, f"{[l for l in mine if f'holds: {w} that' in l]}, and that was to be {line!r}")
            rows = "; ".join(l.split("in which it does not): ", 1)[1] for l in mine if "in each row the longest" in l)
            if rows != facts["rows of it"]:
                a, b = rows.split("; "), facts["rows of it"].split("; "); k = next((i for i, (p, q) in enumerate(zip(a, b)) if p != q), min(len(a), len(b))); bad(n, f"rows: {a[k:k + 1]}, and that was to be {b[k:k + 1]}")
    print(f"holds: {'FAILED' if wrong else 'right'}: {len(told)} told pictures, {textures} textures, each bit of each compared")
    return wrong != 0

if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "check": sys.exit(check(*sys.argv[2:]))
    if len(sys.argv) < 2 or sys.argv[1].startswith("-"): sys.exit(__doc__)
    for path in sys.argv[1:]: tell(path)
