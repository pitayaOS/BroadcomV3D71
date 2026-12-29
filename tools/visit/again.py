#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""again.py <visit> <results> --software <build/visit/job> [--own <newer visit>] [--said <file>] [--spoil <address>] [<scene>...]: what a Raspberry Pi gave in a visit that is over, judged again, without a Pi.

<visit> is the folder that ran there (build/visit/pi), <results> its "results". Of each job they hold all that the GPU left: what was right, and each line of 64 bytes that was not. The V3D in
software of today runs the same job on the same memory, and compare.py says how far the two are apart. So a mended V3D in software, or a better rule, needs no new visit.

    --own <visit>    takes the lines "own" of the same jobs from there, for files that were made before the plug-in said what of its memory means nothing after a job (meaning.py)
    --kept           what is right stays what the visit's files say; only the rule is today's
    --spoil <hex>    one bit of the byte at this address is turned in what the GPU left: to see that it is noticed"""
import glob
import gzip
import mmap
import os
import subprocess
import sys
import tempfile

import compare


def memory_of(lines):
    """The lowest address, the memory before the job, after it, and which spans it has"""
    spans, before, after = [], [], []
    for line in lines:
        if line.startswith("span "):
            w = line.split()
            spans.append((int(w[1], 16), int(w[2], 16)))
        elif line.startswith("@"):
            w = line.split()
            before.append((int(w[0][1:], 16), bytes.fromhex(w[1]) if len(w) > 1 else b""))
        elif line.startswith("right "):
            w = line.split()
            after.append((int(w[1], 16), bytes.fromhex(w[2])))
    low, high = min(a for a, _ in spans), max(a + n for a, n in spans)
    one = bytearray(high - low)
    for a, data in before:
        one[a - low:a - low + len(data)] = data
    two = bytearray(one)
    for a, data in after:
        two[a - low:a - low + len(data)] = data
    return low, one, two, spans


def heads(lines):
    """Which lists or which dispatch, and which memory: the same for two files of the same job"""
    return [line for k, line in enumerate(lines) if k == 0 or line.startswith(("compute ", "tiles ", "span "))]


def software(tool, lines, low, before, own):
    top = max([low + len(before)] + [a + n for a, n in own])
    with tempfile.NamedTemporaryFile(suffix=".memory") as f, tempfile.NamedTemporaryFile("w", suffix=".txt") as job, tempfile.NamedTemporaryFile("r", suffix=".told") as told:
        f.truncate((top + 0x3fff) & ~0x3fff)
        job.write("\n".join(line for line in lines if not line.startswith(("right ", "@", "picture ", "numbers "))) + "\n")
        job.flush()
        with mmap.mmap(f.fileno(), 0) as m:
            m[low:low + len(before)] = bytes(before)
            said = subprocess.run([tool, "--told", told.name, f.name, job.name], capture_output=True, text=True)
            if said.returncode:
                sys.exit("again.py: FAILED: %s" % said.stderr.strip()[:300])
            return bytearray(m[low:low + len(before)]), told.read().splitlines()


def main():
    rest, options = [], {}
    words = iter(sys.argv[1:])
    for w in words:
        if w == "--kept":
            options[w] = True
        elif w.startswith("--"):
            options[w] = next(words)
        else:
            rest.append(w)
    if len(rest) < 2 or ("--software" not in options and "--kept" not in options):
        sys.exit(__doc__)
    visit, results, only = rest[0], rest[1], rest[2:]
    out = open(options["--said"], "w") if "--said" in options else None

    def say(text):
        print(text, flush=True)
        if out:
            out.write(text + "\n")
            out.flush()

    order = {"RIGHT": 0, "NEARLY": 1, "WRONG": 2}
    count, jobs = dict.fromkeys(order, 0), dict.fromkeys(order, 0)
    names = [line.split()[0] for line in open(os.path.join(visit, "plan.txt")).readlines()[4:] if line.strip()]
    for name in names:
        paths = sorted(glob.glob(os.path.join(visit, "jobs", name, "job-*.txt.gz")))
        if not paths or (only and name not in only):
            continue
        worst, says = "RIGHT", []
        for path in paths:
            with gzip.open(path, "rt") as f:
                lines = f.read().splitlines()
            low, before, after, spans = memory_of(lines)
            got, base = bytearray(after), os.path.basename(path)
            saved = os.path.join(results, "%s-%s" % (name, base))
            if os.path.exists(saved):
                with gzip.open(saved, "rt") as f:
                    for line in f:
                        _, a, data = line.split()
                        a, data = int(a, 16) - low, bytes.fromhex(data)
                        got[a:a + len(data)] = data
            told, note = [line for line in lines if line.startswith("own ")], ""
            if "--own" in options:
                newer = os.path.join(options["--own"], "jobs", name, base)
                other = gzip.open(newer, "rt").read().splitlines() if os.path.exists(newer) else []
                theirs = [line for line in other if line.startswith("own ")]
                if heads(other) == heads(lines):
                    told = theirs
                elif not other or any(len(line.split()) > 3 for line in theirs):
                    note = " (which memory means nothing is not known: no newer file of the same job)"
            own = compare.Notes(told).own
            if "--kept" in options:
                right, told = after, told + [line for line in lines if line.startswith(("picture ", "numbers "))]
            else:
                right, more = software(options["--software"], lines, low, before, own)
                told = told + more
            if "--spoil" in options and low <= int(options["--spoil"], 16) < low + len(got):
                got[int(options["--spoil"], 16) - low] ^= 0x40
            told += ["right %x %s" % (low + k, "0" * 128) for k in range(0, len(right), 64) if right[k:k + 64] != before[k:k + 64]]
            apart = compare.Apart(compare.Notes(told), lambda a, n: bytes(right[a - low:a - low + n]))
            for a, n in spans:
                compare.differences(apart.notes, a, bytes(right[a - low:a - low + n]), bytes(got[a - low:a - low + n]), apart)
            verdict = apart.verdict()
            jobs[verdict] += 1
            worst = max(worst, verdict, key=order.get)
            if verdict != "RIGHT" or note:
                says.append("   %s: %s%s: %s" % (base[:-7], verdict, note, "; ".join(apart.says())))
        count[worst] += 1
        say("%s: %s: of %d jobs" % (name, worst, len(paths)))
        for line in says:
            say(line)
    say("again: of %d scenes %s; of %d jobs %s" % (sum(count.values()), ", ".join("%d %s" % (n, w) for w, n in count.items()), sum(jobs.values()), ", ".join("%d %s" % (n, w) for w, n in jobs.items())))
    return 0 if count["WRONG"] == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
