#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""bases.py <the job of the scene "bases"> <the job of "basesindirect">: the draws of the two are the same, once with their numbers in the call and once in a
buffer that a job before the pass writes. So the uniforms of their programs are the same, and among them the base vertices 0, 3, 6 and 9, which the
second job has to look up when it runs. Both jobs were recorded with V3DBASE and an empty V3DCACHE: what they have lies at the same addresses."""
import re
import struct
import subprocess
import sys
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def memory(path):
    pieces = []
    for line in open(path):
        if line.startswith("@"):
            at, data = line[1:].split()
            pieces.append((int(at, 16), bytes.fromhex(data)))
    return pieces


def uniforms(path):
    """The words of each draw's programs, from one program's uniforms to the next"""
    text = subprocess.run([sys.executable, os.path.join(ROOT, "tools/lists.py"), path], capture_output=True, text=True, check=True).stdout
    starts = [int(at, 16) for at in re.findall(r"for (?:drawing|sorting): program 0x[0-9a-f]+, uniforms 0x([0-9a-f]+)", text)]
    # (a stream ends where another one begins or a record; one that is as it was for the draw before is not written again)
    records = [int.from_bytes(bytes.fromhex(word), "little") & ~31 for word in re.findall(r"GL_SHADER_STATE +([0-9a-f]{8})", text)]
    ends = sorted([int(at, 16) for at in re.findall(r"uniforms 0x([0-9a-f]+)", text)] + records)
    pieces, all_ = memory(path), []
    for start in starts:
        end = next(e for e in ends if e > start)
        at, data = next(p for p in pieces if p[0] <= start and end <= p[0] + len(p[1]))
        all_.append(struct.unpack("<%dI" % ((end - start) // 4), data[start - at:end - at]))
    return all_


plain, indirect = uniforms(sys.argv[1]), uniforms(sys.argv[2])
differ = [k for k, (a, b) in enumerate(zip(plain, indirect)) if a[:len(b)] != b[:len(a)]]
steps = [b[k] for a, b in zip(indirect[0::2], indirect[2::2]) for k in range(min(len(a), len(b))) if b[k] == a[k] + 3 and a[k] in (0, 3, 6)]
if len(plain) != 8 or len(indirect) != 8 or differ or sorted(steps) != [3, 6, 9]:
    print("bases: FAILED: %d and %d programs of draws, other uniforms in %s, base vertices %s" % (len(plain), len(indirect), differ or "none", steps))
    sys.exit(1)
print("bases: the four draws have the same uniforms with their numbers in a buffer, base vertices 0, 3, 6 and 9 among them")
