#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""draws.py <job-NNN.txt> [<folder>]: the draws of a job that the plug-in wrote with V3DLISTS, each with the buffers and
textures it was given. With a folder, every buffer of every draw is written there from its address to the end of the piece
of memory that holds it, as draw<n>-vb<i>.bin and draw<n>-fb<i>.bin: for build/airc --vb and --fb, which compile a pipeline
for these contents alone."""
import os
import sys


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    lines = open(sys.argv[1]).read().split("\n")
    pieces = [(int(line.split()[0][1:], 16), bytes.fromhex(line.split()[1]) if len(line.split()) > 1 else b"")
              for line in lines if line.startswith("@")]
    folder = sys.argv[2] if len(sys.argv) > 2 else None
    if folder:
        os.makedirs(folder, exist_ok=True)
    number = 0
    for line in lines:
        if not line.startswith("draw "):
            continue
        words = line.split()
        print(f"draw {number}: {words[1]} of {words[2]} and {words[3]}")
        for word in words[4:]:
            name, value = word.split("=")
            if name.startswith("ft"):
                print(f"    {name}: {value}")
                continue
            address = int(value, 16)
            found = [(start, data) for start, data in pieces if start <= address < start + len(data)]
            if not found:
                print(f"    {name} at 0x{address:x}: not in the job's memory, or nothing but zeros")
                continue
            start, data = found[0]
            rest = data[address - start:]
            print(f"    {name} at 0x{address:x}: {len(rest)} bytes: {rest[:32].hex()}{'...' if len(rest) > 32 else ''}")
            if folder:
                # a buffer's end of zeros is not in the job's file: some back, for what is read past the rest
                open(os.path.join(folder, f"draw{number}-{name}.bin"), "wb").write(rest + bytes(4096))
        number += 1


if __name__ == "__main__":
    main()
