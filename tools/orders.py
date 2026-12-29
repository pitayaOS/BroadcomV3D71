#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""orders.py <folder of jobs> <folder of this Mac's buffers>: the scenes "orders" (tools/scenes.m), their jobs run in build/qpu-run and
compared with what this Mac's GPU stored. (tools/drawjobs.sh runs it.)"""
import os
import struct
import subprocess
import sys

jobs, mac = sys.argv[1:3]
names = ("orderswritten", "ordersread", "paired")
paths = [f"{jobs}/compute-{n:03d}.txt" for n in range(3)]
for part, chain in ((paths[:2], "2"), (paths[2:], "1")):  # what the first writes the second reads
    ran = subprocess.run(["build/qpu-run", "", *part], env=dict(os.environ, QPURUN_CHAIN=chain), capture_output=True, text=True)
    if ran.returncode != 0:
        sys.exit(f"orders.py: FAILED: {ran.stdout}{ran.stderr}")
wrong = 0
for name, path, buffer in zip(names, paths, (None, 0, 1)):
    if buffer is None:
        continue
    theirs = open(f"{mac}/{name}.buffer{buffer}.raw", "rb").read()
    ours = open(f"{path}.buffer{buffer}.raw", "rb").read()[:len(theirs)]
    x, y = (struct.unpack(f"<{len(theirs) // 4}f", b) for b in (ours, theirs))
    far = [i for i in range(len(y)) if not abs(x[i] - y[i]) <= 3e-4 * max(1, abs(y[i]))]  # (what is read of RGBA8 comes in 16 bits)
    print(f"{name}: " + (f"FAILED: {len(far)} of {len(y)} numbers differ, first {far[0]}: {x[far[0]]}, not {y[far[0]]}" if far else f"{len(y)} numbers alike"))
    wrong += bool(far)
sys.exit(wrong != 0)
