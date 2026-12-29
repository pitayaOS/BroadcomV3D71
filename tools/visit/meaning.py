#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""meaning.py <job-*.txt>... --lists <folder>: into each job's file of tools/soft (V3DSOFTJOBS) what the plug-in's own file of the same job (V3DLISTS) knows of its memory: a line
"own <address> <bytes> <what>" for memory that only the job's programs read, threadgroups' own and what threads put aside. A GPU may use it as it likes, and its places there are its own:
tools/visit/visit-linux.py does not compare it.

It guesses nothing from addresses. The two files of a job have to say the same lists or the same dispatch, and what the job writes has to be memory that the plug-in names as stored ("stored
..."), or as such memory, or the sorting half's: a byte that is none of these ends this with 1, for nobody knows then whether it means something."""
import glob
import os
import sys


def lines_of(path, *kinds):
    with open(path) as f:
        return [line.split() for line in f if line.startswith(kinds)]


def ranges(words, first=1):
    return [(int(w[first], 16), int(w[first + 1], 16)) for w in words]


def main():
    at = sys.argv.index("--lists")
    jobs, folder = sys.argv[1:at], sys.argv[at + 1]
    by_order = {}
    for path in glob.glob(os.path.join(folder, "*.txt")):
        order = lines_of(path, "# order ")
        if order:
            by_order[int(order[0][2])] = path
    if len(by_order) != len(jobs):
        sys.exit("meaning.py: FAILED: %d jobs ran, and the plug-in wrote files of %d" % (len(jobs), len(by_order)))
    for path in jobs:
        number = int(os.path.basename(path)[4:-4])
        theirs = by_order[number - 1]
        with open(path) as f, open(theirs) as g:
            own, its = f.readlines(), g.readline()
        before = next((line[len("# shortened, before: "):] for line in own[:3] if line.startswith("# shortened, before: ")), own[0])  # (shorten.py: as the plug-in had it)
        same = (before == its) and lines_of(path, "compute ") == lines_of(theirs, "compute ") and [w[:3] for w in lines_of(path, "tiles ")] == [w[:3] for w in lines_of(theirs, "tiles ")]
        if not same:
            sys.exit("meaning.py: FAILED: %s and %s are not the same job" % (path, theirs))
        lost = lines_of(theirs, "# lost ")
        words = lines_of(theirs, "stored ")
        stored = []
        for _, _, address, row, _, height, rows in words:
            stored.append((int(address, 16), int(row, 16) * (int(height, 16) if int(rows, 16) == 0 else 1)))
        allowed = stored + ranges(lost, 2) + ranges(lines_of(path, "own "))
        for w in lines_of(path, "right "):
            for k in range(0, len(w[2]) // 2, 64):  # (the file has whole lines of 64 bytes; a store may end within one)
                here = int(w[1], 16) + k
                if not any(a < here + 64 and here < a + n for a, n in allowed):
                    sys.exit("meaning.py: FAILED: %s writes at 0x%x, and the plug-in does not say what that is" % (path, here))
        for a, n in ranges(lost, 2):
            for b, m in stored:
                if a < b + m and b < a + n:
                    sys.exit("meaning.py: FAILED: %s: 0x%x is stored, and nobody is said to read it" % (path, max(a, b)))
        first = next((k for k, line in enumerate(own) if line.startswith("span ")), len(own))
        own[first:first] = ["own %s %s %s\n" % (w[2], w[3], " ".join(w[4:])) for w in lost]
        with open(path, "w") as f:
            f.writelines(own)


main()
