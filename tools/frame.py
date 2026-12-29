#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""frame.py <folder>: for tools/frame.sh, whether each case has the frames that it says and the picture that it has with whole frames, and with this Mac's GPU."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import lists
import loads

work = sys.argv[1]
# This Mac's GPU leads an edge between pixels elsewhere, or colours its points otherwise; "goes-on" has no barrier there
APART = {"points", "goes-on", "viewport-between", "reach-of-lines", "reach-of-wide-lines"}


def frames(path):
    """The frame of the binner's half and of the renderer's, as "128x64" """
    text = open(path).read().split("\n")
    first = [int(word, 16) for word in text[0].split()]
    memory = lists.Memory([(int(line.split()[0][1:], 16), bytes.fromhex("".join(line.split()[1:]))) for line in text if line.startswith("@")])
    found = []
    for name, data in loads.commands(memory, first[0], first[1]):
        if name == "TILE_BINNING_MODE_CFG":
            found.append("%dx%d" % tuple(int.from_bytes(data[n:n + 2], "little") + 1 for n in (5, 7)))
            break
    for name, data in loads.commands(memory, first[2], first[3]):
        if name == "TILE_RENDERING_MODE_CFG_COMMON":
            found.append("%dx%d" % tuple(int.from_bytes(data[n:n + 2], "little") for n in (2, 4)))
            break
    return found


def cases(said):
    return {words[1]: words[2:] for words in (row.split() for row in open(said)) if len(words) == 5 and words[0] == "case"}


def far(a, b, most):
    return -1 if len(a) != len(b) else sum(abs(p - q) > most for p, q in zip(a, b)) if a != b else 0


ours, whole, mac = (cases(f"{work}/{side}.txt") for side in ("ours", "whole", "mac"))
bad = cut = less = every = 0
for row in open(f"{work}/ours.txt").read().split("\n"):
    if "FAILED" in row:
        print(row)
for name in ours:
    say = []
    pictures = {side: open(f"{work}/{side}/{name}.raw", "rb").read() if os.path.exists(f"{work}/{side}/{name}.raw") else b"" for side in ("ours", "whole", "mac")}
    if far(pictures["ours"], pictures["whole"], 0) != 0 or not pictures["ours"]:
        say.append(f"{far(pictures['ours'], pictures['whole'], 0)} bytes are not as with whole frames")
    if name in mac and name not in APART and not name.startswith("random") and not 0 <= far(pictures["ours"], pictures["mac"], 3) <= len(pictures["mac"]) * 0.002:
        say.append(f"{far(pictures['ours'], pictures['mac'], 3)} bytes are not as this Mac's")
    want, first, end = ours[name]
    made = [frames(f"{work}/lists/job-{n:03d}{layer}.txt") for n in range(int(first), int(end)) for layer in [""] + [f"-layer{k}" for k in range(1, 9)] if os.path.exists(f"{work}/lists/job-{n:03d}{layer}.txt")]
    made = [f for f in made if f]
    if any(len(f) != 2 or f[0] != f[1] for f in made):
        say.append(f"the two halves have other frames: {made}")
    got = ",".join(f[-1] for f in made)
    if want != "-" and got != want:
        say.append(f"the frames are {got}, and should be {want}")
    for f in made:
        across, down = map(int, f[-1].split("x"))
        cut += (across, down) != (330, 200)
        less += across * down
        every += 1
    if say:
        bad += 1
        print(f"{name}: WRONG: {'; '.join(say)}")
if not ours or ours.keys() != whole.keys():
    bad += 1
    print(f"WRONG: {len(ours)} cases with our frames, {len(whole)} with whole ones")
    print(open(f"{work}/ours.txt").read()[-1500:])
print(f"frame: {'ok' if bad == 0 else 'FAILED'}, {len(ours)} cases, {every} passes, {cut} with a frame that is cut")
sys.exit(bad != 0)
