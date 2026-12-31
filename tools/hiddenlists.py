#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""hiddenlists.py <folder with every draw> <folder with hidden draws left out>...: the binner's lists of the same jobs (V3DLISTS, or V3DSOFTJOBS), made with V3DHIDDEN=0 and without, command by command:

- each draw of the second list is one of the first, in the same order, with the same command, first vertex, indices, programs and all other state; only the clip window may be another
- a draw that comes more than once, or once through a smaller window, has windows within its own that have no pixel in common, and is not where it was
- a first vertex that was told is taken by the draw right after it, and none is told twice
- the renderer's list, and the bytes between the two, are the same; the lists that draws are cut into lie in the job's own memory, in no other list, and (V3DSOFTJOBS says it, V3DLISTS not) 1,024 bytes past them are still the job's
It says how many draws were left out and cut, and how many commands and bytes the binner reads more or less. --different: jobs may differ (it says how many do not match)"""
import gzip, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import lists  # noqa: E402

DRAWS = {"VERTEX_ARRAY_PRIMS", "VERTEX_ARRAY_INSTANCED_PRIMS", "INDEXED_PRIM_LIST", "INDEXED_INSTANCED_PRIM_LIST"}
READ_AHEAD = 1024


def word(data, at, count=4):
    return int.from_bytes(data[at:at + count], "little")


def load(path):
    text = (gzip.open(path, "rt") if path.endswith(".gz") else open(path)).read().split("\n")
    text = [line for line in text if not line.startswith("#")]
    pieces, spans, right = [], [], []
    for line in text[1:]:
        if line.startswith("@"):
            at, *rest = line.split()
            pieces.append((int(at[1:], 16), bytes.fromhex("".join(rest))))
        elif line.startswith("span "):
            spans.append((int(line.split()[1], 16), int(line.split()[2], 16)))
        elif line.startswith("right "):
            right.append(line)
    pieces.sort()
    if any(line.startswith("own ") for line in text):  # a file for a V3D: runs of 64 bytes, without those that are 0
        whole = {}
        for at, data in pieces:
            for k in range(0, len(data), 64): whole[at + k] = data[k:k + 64]
        return [int(w, 16) for w in text[0].split()], Lines(whole, spans), right
    return [int(w, 16) for w in text[0].split()], lists.Memory(pieces), right


class Lines:
    def __init__(self, whole, spans):
        self.whole, self.pieces = whole, []
        self.spans = spans

    def read(self, at, count):
        if not any(a <= at and at + count <= a + n for a, n in self.spans): return None
        first = at // 64 * 64
        return b"".join(self.whole.get(k, b"\0" * 64) for k in range(first, at + count, 64))[at - first:at - first + count]


def kind(name, data):
    for flags in ("FLAT_SHADE_FLAGS", "NON_PERSPECTIVE_FLAGS", "CENTROID_FLAGS"):
        if name.endswith(flags): return flags if name.startswith("ZERO") else f"{flags} {data[1] & 15}"
    if name == "BLEND_CFG": return f"BLEND_CFG {data[-1]}"
    if name == "STENCIL_CFG": return f"STENCIL_CFG {data[4] >> 4}"
    return name


def walk(memory, start, end, table, says):
    """Every draw: (command, first vertex, window, state), and what was read: [(from, to)]"""
    draws, told, base, window, at, commands, read, first, nothing = [], {}, None, None, start, 0, 0, start, 0
    runs = []
    while at != end:
        byte = memory.read(at, 1)
        length, names = table.get(byte[0], (0, None)) if byte else (0, None)
        data = memory.read(at, length) if length else None
        if data is None or commands > 2000000:
            says(f"the list goes wrong at {at:#x}")
            return draws, runs, commands, read, nothing
        name = lists.named(names, data) or "?"
        commands += 1; read += length
        if name == "NOP": nothing += 1
        elif name == "BRANCH":
            if base is not None: says("a way to elsewhere between a first vertex and its draw")
            runs.append((first, at + length)); at = first = word(data, 1)
            continue
        elif name == "CLIP_WINDOW":
            left, top, wide, high = (word(data, n, 2) for n in (1, 3, 5, 7)); window = (left, top, left + wide, top + high)
        elif name == "BASE_VERTEX_BASE_INSTANCE":
            if base is not None: says("a first vertex that no draw took")
            base = bytes(data)
        elif name in DRAWS:
            state = dict(told)
            if not name.startswith("INDEXED"): state.pop("INDEX_BUFFER_SETUP", None)
            draws.append((bytes(data), base, window, state, at)); base = None
        else:
            if name.startswith("ZERO_ALL"): told = {k: v for k, v in told.items() if not k.startswith(kind(name, data))}
            told[kind(name, data)] = bytes(data)
        at += length
    if base is not None: says("a first vertex that no draw took")
    runs.append((first, end))
    return draws, runs, commands, read, nothing


def same_state(a, b):
    return [k for k in sorted(set(a) | set(b)) if a.get(k) != b.get(k)]


def compare(one, two, table, says):
    (ends, memory, right), (ends2, memory2, right2) = one, two
    if ends[:3:2] != ends2[:3:2] or ends[3] != ends2[3]: says(f"other ends: {ends} and {ends2}")
    every, runs, commands, read, nothing = walk(memory, ends[0], ends[1], table, says)
    some, runs2, commands2, read2, nothing2 = walk(memory2, ends2[0], ends2[1], table, says)
    if memory.read(ends[2], ends[3] - ends[2]) != memory2.read(ends2[2], ends2[3] - ends2[2]): says("another renderer's list")
    if right != right2: says("the pictures of the two are not the same")
    left = cut = windows = 0
    at = k = 0
    while k < len(every):
        command, base, window, state, place = every[k]
        parts = []
        while at < len(some):
            c, b, w, s, own = some[at]
            inside = w is not None and window is not None and w[0] >= window[0] and w[1] >= window[1] and w[2] <= window[2] and w[3] <= window[3]
            # (where it always was it has to have all of its window: through others it goes in a list of its own)
            if (c, b) != (command, base) or (own == place and w != window) or not inside or same_state(state, s): break
            if parts and (w == window or parts[-1] == window or any(max(w[0], p[0]) < min(w[2], p[2]) and max(w[1], p[1]) < min(w[3], p[3]) for p in parts)): break
            # one like this one may be the next draw of the first list, where this is whole
            parts.append(w); at += 1
            if w == window: break
        if not parts:
            left += 1
        elif parts != [window]:
            cut += 1; windows += len(parts)
        k += 1
    if at != len(some):
        c, b, w, s, _ = some[at]
        near = min(range(len(every)), key=lambda i: (every[i][0] != c or every[i][1] != b, len(same_state(every[i][3], s))))
        says(f"draw {at + 1} of {len(some)} is none of the {len(every)} in their order: window {w}; the most like it is {near + 1}, with another {', '.join(same_state(every[near][3], s)) or 'place'}, window {every[near][2]}")
    # where the lists of the cut draws are
    for a, b in sorted(set(runs2) - set(runs)):
        if any(x <= a < y for x, y in runs): continue  # a piece of a list that was there already
        if isinstance(memory2, Lines) and memory2.read(a, b - a + READ_AHEAD) is None: says(f"{READ_AHEAD} bytes past the list {a:#x} to {b:#x} are not the job's")
        if a < ends2[3] and b > ends2[2] or any(a < y and b > x for x, y in runs): says(f"the list {a:#x} to {b:#x} is over another one")
    return dict(draws=len(every), left=left, cut=cut, windows=windows, commands=commands2 - commands, bytes=read2 - read, nothing=nothing2 - nothing, more=len(some) - len(every))


def main():
    args = [a for a in sys.argv[1:] if a != "--different"]
    if len(args) < 2: sys.exit(__doc__)
    table, wrong, jobs, total, more, lonely, touched = lists.commands(), 0, 0, {}, 0, 0, 0
    names = lambda folder: {n.replace(".gz", ""): n for n in os.listdir(folder) if n.startswith("job-")}
    first = names(args[0])
    for folder in args[1:]:
        second = names(folder)
        if set(first) != set(second): lonely += len(set(first) ^ set(second))
        for name in sorted(set(first) & set(second)):
            one, two = load(os.path.join(args[0], first[name])), load(os.path.join(folder, second[name]))
            if len(one[0]) != 4 or one[0][2] == one[0][3]: continue
            said = []; jobs += 1
            got = compare(one, two, table, said.append)
            touched += got["left"] + got["cut"] != 0
            more += got["more"] > 0
            for k, v in got.items(): total[k] = total.get(k, 0) + v
            for line in list(dict.fromkeys(said))[:4]: print(f"{folder}/{name}: {line}")
            wrong += bool(said)
    if lonely and "--different" not in sys.argv: print(f"{lonely} jobs are in one folder alone"); wrong += lonely
    t = total or dict.fromkeys(("draws", "left", "cut", "windows", "commands", "bytes", "nothing", "more"), 0)
    print(f"hiddenlists: {jobs} jobs, {touched} of them with hidden draws; {t['draws']} draws, {t['left']} left out, {t['cut']} through {t['windows']} windows; the binner has {t['more']:+d} draws ({more} jobs have more than before), {t['commands']:+d} commands "
          f"({t['nothing']} that do nothing), {t['bytes']:+d} bytes to read; {wrong} wrong")
    sys.exit(wrong != 0)


if __name__ == "__main__":
    main()
