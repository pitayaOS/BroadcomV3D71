#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""metallib.py <library.metallib> [folder]: the functions of a compiled Metal library, by kind; with a folder, each function's LLVM
bitcode goes there as <name>.bc, which a stock llvm-dis reads (macOS 26.5's libraries, LLVM 23).

A library can be a fat file with one slice of Metal's own format (magic MTLB: the functions as AIR, which is LLVM bitcode) and
slices of machine code for Apple's GPUs: QuartzCore's default.metallib has 18 of those, which are of no use here."""
import collections
import os
import struct
import sys

KINDS = {0: "vertex", 1: "fragment", 2: "kernel", 3: "unqualified", 4: "visible", 5: "extern", 6: "intersection", 7: "mesh", 8: "object"}


def air_slice(data):
    """The MTLB part of the file, or None"""
    if data[:4] == b"MTLB":
        return data
    if data[:4] == b"\xca\xfe\xba\xbe":
        for i in range(struct.unpack_from(">I", data, 4)[0]):
            _, _, offset, size, _ = struct.unpack_from(">5I", data, 8 + 20 * i)
            if data[offset:offset + 4] == b"MTLB":
                return data[offset:offset + size]
    return None


def functions(data):
    """(name, kind, bitcode) of each function"""
    _, table, _, _, _, _, _, bitcode, _ = struct.unpack_from("<9Q", data, 16)
    at = table + 4
    for _ in range(struct.unpack_from("<I", data, table)[0]):
        end = at + struct.unpack_from("<I", data, at)[0]
        p, name, kind, offsets, size = at + 4, None, None, None, 0
        while p < end and data[p:p + 4] != b"ENDT":
            tag, length = data[p:p + 4], struct.unpack_from("<H", data, p + 4)[0]
            body = data[p + 6:p + 6 + length]
            p += 6 + length
            if tag == b"NAME":
                name = body.rstrip(b"\0").decode()
            elif tag == b"TYPE":
                kind = KINDS.get(body[0], str(body[0]))
            elif tag == b"OFFT":
                offsets = struct.unpack("<3Q", body)   # of its public and private metadata and of its bitcode
            elif tag == b"MDSZ":
                size = struct.unpack("<Q", body)[0]
        yield name, kind, data[bitcode + offsets[2]:bitcode + offsets[2] + size]
        at = end


def main():
    data = air_slice(open(sys.argv[1], "rb").read())
    if data is None:
        sys.exit("no MTLB in it")
    found = list(functions(data))
    kinds = collections.Counter(kind for _, kind, _ in found)
    print(f"{len(found)} functions:", ", ".join(f"{n} {kind}" for kind, n in kinds.most_common()), f"; {sum(len(b) for _, _, b in found)} bytes of bitcode")
    if len(sys.argv) > 2:
        os.makedirs(sys.argv[2], exist_ok=True)
        for name, _, bitcode in found:
            with open(os.path.join(sys.argv[2], name.replace("/", "_") + ".bc"), "wb") as f:
                f.write(bitcode)


if __name__ == "__main__":
    main()
