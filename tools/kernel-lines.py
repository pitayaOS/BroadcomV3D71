#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""kernel-lines.py <the kernel's log> [<part of a program's name>]: with v3dperf=2 and v3dlog=1 the lines of v3dperf and v3dpicture come through the kext in pieces. This puts them together again,
each with its time and program, as tools/picture.py and people read them."""
import re, sys
whose = sys.argv[2] if len(sys.argv) > 2 else ""
open_lines, done = {}, []
for row in open(sys.argv[1], errors="replace"):
    m = re.search(r"(?:^|BroadcomV3D71: |\d )([^:\[\]]*?)\[(\d+)\]: (v3dperf: |v3dpicture |v3dperf\+ )(.*)", row.rstrip("\n"))
    if not m or whose not in m[1]: continue
    key, at = (m[1], m[2]), re.search(r"\d\d:\d\d:\d\d(\.\d+)?", row)
    if m[3] == "v3dperf+ ":
        if key in open_lines: open_lines[key][1] += m[4]
    else:
        open_lines[key] = [at[0] if at else "", m[3] + m[4]]; done.append((key, open_lines[key]))
for (name, number), (at, text) in done: print(f"{at} {name}[{number}]: {text}")
