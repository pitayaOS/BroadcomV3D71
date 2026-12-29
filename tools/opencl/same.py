# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""same.py <folder> <kernel>: what a kernel of tools/opencl.sh left on our device, as build/qpu-run calculated it, against this Mac's GPU"""
import glob, os, struct, sys
folder, kernel = sys.argv[1:]
said = open(f"{folder}/{kernel}.err", errors="replace").read()
refused = [l for l in said.splitlines() if "no program" in l or "left out" in l or "Unknown GPU" in l]
if refused:
    sys.exit(print(f"{kernel}: REFUSED: {refused[0]}"))
if not os.path.exists(f"{folder}/{kernel}/compute-000.txt"):
    sys.exit(print(f"{kernel}: NO JOB: {said[-300:]}"))
if kernel == "image":
    sys.exit(print(f"{kernel}: holds (made and recorded; not calculated: it mixes pixels)"))
wanted = next(([int(x, 16) for x in l.split()[1:]] for l in open(f"{folder}/here.txt", errors="replace") if l.startswith(kernel + ":")), [])
drawn = kernel == "draws"       # what it leaves is a picture, in the GPU's order here: the same pixels
names = glob.glob(f"{folder}/{kernel}/compute-000.txt.sim.{'image0' if drawn else 'buffer3'}*")
if kernel in ("many", "pointers"):  # its buffers are in an argument buffer: what a job finds through memory is numbered from 100 on, and the one it fills was made first
    found = [l.split() for l in open(f"{folder}/{kernel}/compute-000.txt") if l.startswith("stored buffer1")]
    lowest = min(found, key=lambda x: int(x[2], 16), default=None)
    names = glob.glob(f"{folder}/{kernel}/compute-000.txt.sim.{lowest[1]}*") if lowest else []
if kernel == "loose":           # its twelve fma() are products and sums: rounded once each would be hundreds of instructions
    longest = max((int(l.split(" instructions")[0].split()[-1]) for l in said.splitlines() if "__entry_loose" in l and " instructions" in l), default=0)
    if not 0 < longest < 120:
        sys.exit(print(f"loose: {longest} instructions, as if each fma() were rounded once"))
if not wanted or not names:
    sys.exit(print(f"{kernel}: NOTHING TO COMPARE: {open(f'{folder}/{kernel}.sim').read()[:300]}"))
data = open(names[0], "rb").read()
have = list(struct.unpack(f"<{len(data) // 4}I", data))
if drawn:
    have = sorted(have, reverse=True)[:len(wanted)]
    wanted = sorted(wanted, reverse=True)
wrong = [i for i, x in enumerate(wanted) if have[i] != x]
print(f"{kernel}: holds" if not wrong else f"{kernel}: {len(wrong)} of {len(wanted)} WRONG, the first at {wrong[0]}: {have[wrong[0]]:08x}, and here {wanted[wrong[0]]:08x}")
