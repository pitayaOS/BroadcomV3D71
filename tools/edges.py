#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""edges.py <job> <picture>: a job of tools/scenes.m that draws one triangle over half of 64 x 64 pixels, those right of the line from corner to corner.
Its fragment program runs in build/qpu-run with that edge, where pixels beside it run along and paint nothing, and the picture, 32-bit floats, is
compared with the one that this Mac's GPU drew. The vertices hand on 0.625 whatever it is, and lie 0.5 deep. tools/drawjobs.sh runs it."""
import array, os, sys, tempfile
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import drawjobs, lists

SIDE = 64
name = os.path.basename(sys.argv[2]).split(".")[0]
drawjobs.TABLE = lists.commands()
theirs = array.array("f", open(sys.argv[2], "rb").read())
os.environ["QPURUN_EDGE"] = "1"
with tempfile.TemporaryDirectory() as folder:
    try:
        ours = drawjobs.painted(sys.argv[1], folder + "/edge", SIDE, "depth 3f000000\n" + "varying 3f200000 0 0\n" * 2)
    except drawjobs.Unknown as why:
        sys.exit(f"{name}: FAILED: {why}")
# which of the two takes the pixels that the line goes through is each one's own rule
both = [i for i in range(SIDE * SIDE) if ours[4 * i + 3] == 1 and theirs[4 * i + 3] == 1]
far = [i for i in both if ours[4 * i:4 * i + 4] != theirs[4 * i:4 * i + 4]]
beside = sum(1 for i in both if i % SIDE // 2 == i // SIDE // 2)
if far or len(both) < SIDE * (SIDE - 1) // 2:
    first = f"; first at {far[0] % SIDE} {far[0] // SIDE}: {list(ours[4 * far[0]:4 * far[0] + 4])}, not {list(theirs[4 * far[0]:4 * far[0] + 4])}" if far else ""
    sys.exit(f"{name}: FAILED: {len(far)} of {len(both)} pixels differ{first}")
print(f"{name}: {len(both)} pixels alike, {beside} of them in squares that the edge goes through")
