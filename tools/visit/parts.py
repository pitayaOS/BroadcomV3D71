#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""parts.py <jobs/scene> <jobs/new scene> memoryless|drawless|neither: the jobs of a scene of times/ once more, to see what a job's time goes to:

- memoryless: its tiles are neither loaded nor stored. All is drawn as before
- drawless: its tiles are loaded and stored, and nothing is drawn into them. The triangles are sorted as before
- neither: only the sorting and the way over the tiles are left

Only the lists of what each tile does are changed, in their places: a load or the way to a tile's draws becomes commands that do nothing, and a store one that stores no buffer (a tile's list needs one).
What the pictures show is wrong then, and the functions sample other pixels, but as many. So such jobs belong into times/ alone, where nobody compares. It says how many commands it changed."""
import gzip
import os
import sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.realpath(__file__)), ".."))
import hiddenlists  # noqa: E402
import lists  # noqa: E402

NOP, NO_BUFFER = 1, 8  # the opcode, and "none" in the lowest four bits of what a store takes


def commands_of(memory, start, end, table, path):
    at = start
    while at != end:
        byte = memory.read(at, 1)
        length, names = table.get(byte[0], (0, None)) if byte else (0, None)
        data = memory.read(at, length) if length else None
        if data is None or at > end:
            sys.exit("parts.py: FAILED: %s: the list goes wrong at %#x" % (path, at))
        yield at, bytes(data), lists.named(names, data) or "?"
        at += length


def changed(path, what, table):
    (_, _, start, end), memory, _ = hiddenlists.load(path)
    tiles = [(hiddenlists.word(d, 1), hiddenlists.word(d, 5)) for _, d, name in commands_of(memory, start, end, table, path) if name == "START_ADDRESS_OF_GENERIC_TILE_LIST"]
    if not tiles:
        sys.exit("parts.py: FAILED: %s: no list of what a tile does" % path)
    new, count = [], dict(loads=0, stores=0, draws=0)
    for a, b in sorted(set(tiles)):
        stored = False
        for at, data, name in commands_of(memory, a, b, table, path):
            if name == "LOAD_TILE_BUFFER_GENERAL" and what != "drawless":
                new.append((at, bytes([NOP]) * len(data)))
                count["loads"] += 1
            elif name == "STORE_TILE_BUFFER_GENERAL" and what != "drawless":
                new.append((at, bytes([NOP]) * len(data) if stored else bytes([data[0], NO_BUFFER]) + bytes(len(data) - 2)))
                stored = True
                count["stores"] += 1
            elif name == "END_OF_TILE_MARKER":
                stored = False
            elif name == "BRANCH_TO_IMPLICIT_TILE_LIST" and what != "memoryless":
                new.append((at, bytes([NOP]) * len(data)))
                count["draws"] += 1
    return new, count


def main():
    if len(sys.argv) != 4 or sys.argv[3] not in ("memoryless", "drawless", "neither"):
        sys.exit(__doc__)
    source, to, what = sys.argv[1:]
    os.mkdir(to)
    table, all_of, jobs = lists.commands(), dict(loads=0, stores=0, draws=0), 0
    for name in sorted(os.listdir(source)):
        with gzip.open(os.path.join(source, name), "rt") as f:
            text = f.read()
        if any(line.startswith(("right ", "picture ")) for line in text.split("\n")):
            sys.exit("parts.py: FAILED: %s is compared with something: only for times/" % name)
        ends = text.split("\n", 1)[0].split()
        if len(ends) == 4 and ends[2] != ends[3]:
            new, count = changed(os.path.join(source, name), what, table)
            for k, v in count.items():
                all_of[k] += v
            text += "".join("@%x %s\n" % (at, data.hex()) for at, data in new)  # what comes later in the file counts
            jobs += 1
        with gzip.open(os.path.join(to, name), "wt") as f:
            f.write(text)
    if (what != "drawless") != (all_of["loads"] + all_of["stores"] > 0) or (what != "memoryless") != (all_of["draws"] > 0):
        sys.exit("parts.py: FAILED: %s: nothing to change: %s" % (what, all_of))
    print("%s: %d jobs without %d loads, %d stores, %d ways to the draws" % (os.path.basename(to), jobs, all_of["loads"], all_of["stores"], all_of["draws"]))


main()
