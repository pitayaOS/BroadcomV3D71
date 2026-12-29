#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""listedkernels.py <folder of jobs> <folder of this Mac's buffers>: the scenes "listedkernels" (tools/scenes.m), their jobs run in build/qpu-run
one after the other, as each reads what the one before it wrote, and compared with what this Mac's GPU stored. (tools/drawjobs.sh runs it.)"""
import os
import subprocess
import sys

jobs, mac = sys.argv[1:3]
names = [line.split()[1] for line in open(f"{mac}/scenes.txt")]
made = sorted(f for f in os.listdir(jobs) if f.startswith("compute-") and f.endswith(".txt"))
if len(names) == 0 or len(made) != len(names):
    sys.exit(f"listedkernels.py: FAILED: {len(made)} jobs for {len(names)} dispatches")
paths = [f"{jobs}/{f}" for f in made]
for one in sorted({name[:-1] for name in names}):  # "list0a", "list0b", ...: a list's own, whose memory another's may have later
    chain = [path for name, path in zip(names, paths) if name[:-1] == one]
    ran = subprocess.run(["build/qpu-run", "", *chain], env=dict(os.environ, QPURUN_STRICT="1", QPURUN_CHAIN=str(len(chain))), capture_output=True, text=True)
    if ran.returncode != 0:
        sys.exit(f"listedkernels.py: FAILED: {ran.stdout}{ran.stderr}")
wrong = 0
for name, path in zip(names, paths):
    theirs, ours = open(f"{mac}/{name}.buffer0.raw", "rb").read(), open(f"{path}.buffer0.raw", "rb").read()
    far = [i for i in range(0, len(theirs), 4) if ours[i:i + 4] != theirs[i:i + 4]]
    if far or not any(theirs):
        print(f"{name}: FAILED: {len(far)} of {len(theirs) // 4} words differ" + (f", first {far[0] // 4}: {ours[far[0]:far[0] + 4].hex()}, not {theirs[far[0]:far[0] + 4].hex()}" if far else ", all are 0"))
    wrong += bool(far or not any(theirs))
print(f"listedkernels.py: {len(names)} dispatches of lists, {wrong} FAILED" if wrong else f"listedkernels.py: {len(names)} dispatches of lists, all as this Mac's GPU stores them")
sys.exit(wrong != 0)
