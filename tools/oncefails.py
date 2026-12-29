#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""oncefails.py <oncefails, built> <functions>: tools/oncefails.m with each of its first 30 jobs failing, in every way that V3DSOFTFAIL knows, one or some in a row, with every switch of BroadcomV3D71Together.h.
once-machine.sh runs it."""
import concurrent.futures
import os
import subprocess
import sys

program, functions = sys.argv[1:3]
ways = [{"V3DCOPIED": "2", "V3DJOINED": "1", "V3DWAITS": "3"}, {}, {"V3DCOPIED": "0", "V3DWAITS": "3"}, {"V3DCOPIED": "0", "V3DJOINED": "0"}]
jobs = []
for way in ways:
    jobs.append((way, None))
    for n in range(1, 31):
        jobs += [(way, f"{n}:late"), (way, f"{n}:none")]
    for n in range(1, 31, 2):
        jobs += [(way, f"{n}:none,{n + 1}:none"), (way, f"{n}:full,{n + 1}:full,{n + 2}:full"), (way, f"{n}:late,{n + 1}:none")]


def run(job):
    way, fails = job
    done = subprocess.run([program, functions], env=dict(os.environ, **way, **({"V3DSOFTFAIL": fails} if fails else {})), capture_output=True, text=True, timeout=300)
    return way, fails, done.returncode, done.stdout.splitlines()


wrong = failed = 0
with concurrent.futures.ThreadPoolExecutor(3) as pool:
    for way, fails, code, lines in pool.map(run, jobs):
        failed += bool(lines) and " 0 command" not in lines[-1]
        if code != 0:
            wrong += 1
            print(way, fails, lines[:2])
print(f"oncefails: {len(jobs)} runs, {failed} of them with a command buffer that failed: {wrong} wrong")
sys.exit(wrong != 0 or failed == 0)
