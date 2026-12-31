#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""replay.py <folder of jobs> [<first> [<last>]]: the render passes that a Pi has recorded, run again on this Mac by the V3D in software, without the program that drew them.

How to record: V3DLISTS=<folder> V3DBASE=1 before the program on the Pi. Each pass is a file then, with the commands, the programs and all the memory that it reads, as it was on the chip. The same with
V3DLOG=1 and what was drawn before it, if that is what makes the picture wrong. The files hold programs made of whoever's functions these were: they stay on this Mac.

How it is done: a pass's memory is laid out from its file, tools/visit/job.c runs the pass there, and its targets are compared with what the chip made of them. That stands in the later passes' files: a
picture that one of them samples or loads is there as the chip left it. So a line for each pass says how many of the bytes are the chip's, and the first that is far off is where to look.
CHAIN=1: a pass gets what the passes before it gave HERE, and no more what the chip gave. That is for a change: with another build/soft (SOFTOUT) or other bytes (below) it shows what comes of it at the end.
PUT=<job>:<address, hex>:<bytes, hex>[,...]: these bytes are in the memory before that job, an infinity in one pixel, say, or a draw's count of indices as 0. TO=<folder>: every target as a file, <job>.<target>, its
rows as they lie in memory; the last line says what the last one is. A pass takes two or three seconds, so run it through tools/slot.sh.

So a picture that the chip draws wrongly can be followed pass by pass; and PUT shows which pixel of which pass a wrong value comes from."""
import os
import re
import subprocess
import sys
import tempfile

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOFT = os.environ.get("SOFTOUT", os.path.join(ROOT, "build/soft"))


def runner(folder):
    """tools/visit/job.c with the V3D in software, as tools/visit/make.sh builds it"""
    mesa = os.path.join(ROOT, "build/mesa/out/src")
    program = os.path.join(folder, "job")
    parts = [os.path.join(SOFT, n) for n in ("softgpu.o", "blocks.o", "tiling.o")]
    if not all(os.path.exists(p) for p in parts):
        sys.exit("replay.py: no build/soft: tools/soft/build.sh first")
    subprocess.run(["xcrun", "clang", "-O2", "-I" + os.path.join(ROOT, "BroadcomV3D71"), os.path.join(ROOT, "tools/visit/job.c"), *parts,
                    *(os.path.join(mesa, n) for n in ("broadcom/qpu/libbroadcom_qpu.a", "util/libmesa_util.a", "util/libmesa_util_simd.a", "c11/impl/libmesa_util_c11.a")),
                    "-framework", "Foundation", "-lz", "-o", program], check=True)
    return program


class Job:
    def __init__(self, path):
        self.path, self.pieces, self.lines, self.stored, self.sampled, self.named = path, {}, [], [], [], set()
        spans = []
        for line in open(path):
            if line[0] == "@":
                at, data = line[1:].split(" ", 1)
                self.pieces[int(at, 16)] = np.frombuffer(bytes.fromhex(data.strip()), np.uint8)
                continue
            self.lines.append(line)
            words = line.split()
            if line.startswith("stored "):        # colour<k> <address> <bytes of a row> <width> <height>, or copy<k> <address> <bytes>
                self.stored.append((words[1], *(int(w, 16) for w in words[2:])))
            elif line.startswith("sampled "):     # rows' address, bytes of a row, width, height, bytes of a pixel; the copy in the GPU's order: address, layout, padded height
                self.sampled.append(tuple(int(w, 16) for w in words[1:]))
            elif line.startswith("span "):
                spans.append((int(words[1], 16), int(words[2], 16)))
            elif line.startswith("draw "):
                self.named.update(int(w, 16) for w in re.findall(r"\bt?[a-z]*t\d+=\d+x\d+x\d+:\d+@([0-9a-f]+)", line))
        ends = [a + len(d) for a, d in self.pieces.items()] + [a + n for a, n in spans] + [r[0] + r[1] for r in self.made()]
        self.size = (max(ends) + 0x400000) & ~0x3fff
        self.passes = any(l.startswith("target ") for l in self.lines)

    def made(self):
        """(address, bytes, name, bytes of a row, width, height) of what the pass stores"""
        return [(s[1], s[2] * s[4], s[0], s[2], s[3], s[4]) if s[0].startswith("colour") else (s[1], s[2], s[0], 0, 0, 0) for s in self.stored]

    def memory(self):
        m = np.zeros(self.size, np.uint8)
        for at, data in self.pieces.items():
            m[at:at + len(data)] = data
        return m

    def run(self, program, memory, folder):
        with tempfile.NamedTemporaryFile(dir=folder) as f, tempfile.NamedTemporaryFile("w", dir=folder) as j:
            f.write(memory.tobytes())
            f.flush()
            j.write("".join(self.lines))
            j.flush()
            told = subprocess.run([program, f.name, j.name], capture_output=True, text=True)
            if told.returncode:
                sys.exit(f"replay.py: {os.path.basename(self.path)}: {told.stderr.strip().split(': ', 1)[-1]}")
            return np.fromfile(f.name, np.uint8)


def places(width, height, each, room, folder, known={}):
    """where each pixel of a picture is in its copy in the GPU's order, asked of build/untile with a copy that says so itself"""
    key = (width, height, each)
    if key not in known:
        sums = np.zeros((height, width), np.int64)
        for shift in range(0, 24, 8):   # (a byte at a time, so that pixels of one byte can say it, too)
            index = np.arange(room // each, dtype=np.int64)
            copy = np.repeat((index >> shift & 255).astype(np.uint8), each)
            with open(os.path.join(folder, "copy"), "wb") as f:
                f.write(copy.tobytes())
            with open(os.path.join(folder, "how"), "w") as f:
                f.write(f"{width} {height} 1 1 1 0 {each}")
            rows = subprocess.run([os.path.join(ROOT, "build/untile"), f.name.replace("how", "copy"), f.name], capture_output=True, check=True).stdout
            sums += np.frombuffer(rows, np.uint8).reshape(height, width, each)[..., 0].astype(np.int64) << shift
        known[key] = sums * each
    return known[key]


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    files = sorted(os.path.join(sys.argv[1], n) for n in os.listdir(sys.argv[1]) if re.fullmatch(r"job-\d+\.txt", n))
    first = int(sys.argv[2]) if len(sys.argv) > 2 else 0
    last = int(sys.argv[3]) if len(sys.argv) > 3 else len(files) - 1
    chain, to = os.environ.get("CHAIN") == "1", os.environ.get("TO")
    put = [(int(k), int(at, 16), bytes.fromhex(b)) for k, at, b in (p.split(":") for p in os.environ.get("PUT", "").split(",") if p)]
    made = {}       # address: (job, bytes, name, bytes of a row, width, height, what came out here)
    with tempfile.TemporaryDirectory() as folder:
        program = runner(folder)
        for k in range(first, last + 1):
            job = Job(files[k])
            if not job.passes:
                continue
            memory = job.memory()
            there = np.zeros(job.size, bool)
            for at, data in job.pieces.items():
                there[at:at + len(data)] = True
            said = []
            own = {(m[0], m[1]) for m in job.made()}
            copies = {s[5] for s in job.sampled} | job.named
            for at, (by, count, name, row, width, height, out) in made.items():   # what this pass loads, and copies that a pass has stored itself
                mask = there[at:at + count] if at + count <= job.size else there[:0]
                if len(mask) == count and mask.any() and ((at, count) in own or (name.startswith("copy") and at in copies)):
                    said.append(f"{name} of {by}: {(memory[at:at + count][mask] == out[mask]).mean():.4f}")
                    if chain:
                        memory[at:at + count][mask] = out[mask]
            for at, row, width, height, each, copy, *_ in job.sampled:            # copies that the processor made of rows
                by = made.get(at)
                if by is None or by[3:6] != (row, width, height) or copy not in job.pieces or row < width * each:
                    continue        # (none of these passes made it, or its copy has another format than its rows)
                where = copy + places(width, height, each, len(job.pieces[copy]), folder)[..., None] + np.arange(each)
                rows = by[6].reshape(height, row)[:, :width * each].reshape(height, width, each)
                said.append(f"picture of {by[0]}: {(memory[where] == rows).mean():.4f}")
                if chain:
                    memory[where] = rows
            for which, at, data in put:
                if which == k:
                    memory[at:at + len(data)] = np.frombuffer(data, np.uint8)
            after = job.run(program, memory, folder)
            for at, count, name, row, width, height in job.made():
                made[at] = (k, count, name, row, width, height, after[at:at + count].copy())
                if to:
                    os.makedirs(to, exist_ok=True)
                    after[at:at + count].tofile(os.path.join(to, f"{k:03d}.{name}"))
            size = next((f"{m[4]} x {m[5]}, {m[3]} bytes a row" for m in job.made() if m[2].startswith("colour")), "stores no colour")
            print(f"{k:3d}: {size}; the chip's own of what it takes: {', '.join(said) or 'nothing of these passes'}", flush=True)


if __name__ == "__main__":
    main()
