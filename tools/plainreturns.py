#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""plainreturns.py [--pi] <Mach-O file>...: return addresses are not signed any more in the arm64e part of these files; with --pi no pointer is.

arm64e code signs each return address and checks it (pacibsp ... retab), and the pointers that it calls (blraa, autda). The Pi's Cortex-A76
has none of these instructions: the changed XNU kernel that starts macOS on the Pi gets an exception the first time each one runs, in every
process again, makes the process a copy of the page, puts a plain one there and empties all instruction caches.
Here they are replaced beforehand, by the same plain ones.
Without --pi only what a function does with its own return address, which runs on every processor: for the compiler, a library that no
exception goes through. (Where addresses are signed, as on a Mac, the system's unwinder checks those of each function on the way, and ends
the program at one that is not signed. The plug-in throws as Metal asks: tools/calls.m.)
With --pi all of it, for the Pi alone: there nobody signs anything, neither the loader nor the other libraries nor the unwinder. On a
Mac the loader signs, and a program with such a plug-in ends at its first call. The compiler's flags for it will not do: Apple's
libunwind.h, which Mesa includes, refuses them, and LLVM would have to be built again.

The file has to be signed after this.

And for both parts: a file with an instruction of those that Apple's compiler takes for granted on arm64 and a Cortex-A76 has not is
refused. LLVM's own hash had four eor3 (SHA3), which 2,318 of 3,800 of macOS's functions ran through as they were read; tools/compiler.sh
compiles that file apart."""
import array
import struct
import sys

NOP, RET = 0xD503201F, 0xD65F03C0
RETURNS = {0xD503237F: NOP, 0xD503233F: NOP,    # pacibsp, paciasp
           0xD50323FF: NOP, 0xD50323BF: NOP,    # autibsp, autiasp
           0xD65F0FFF: RET, 0xD65F0BFF: RET}    # retab, retaa


def plain_one(i):
    """what the Pi's kernel puts in the place of an instruction for signed pointers when it first runs; None: it leaves it"""
    if i & 0xFEFFF800 in (0xD61F0800, 0xD63F0800):              # braa, blraa and their like: br, blr
        return i & 0xFEFFF800 & ~0x800 | i & 0x3E0
    if i & 0xFFFF0000 == 0xDAC10000 and i >> 10 & 0x3F <= 17:   # pacia, autda, xpaci and their like
        return NOP
    return RETURNS.get(i)


ARM64, ARM64E = 0x0100000C, 2
LACKS = [("SHA3: eor3, bcax", 0xFFC08000, 0xCE000000), ("SHA3: rax1", 0xFFE0FC00, 0xCE608C00), ("SHA3: xar", 0xFFE00000, 0xCE800000),
         ("LRCPC2: ldapur, stlur", 0x3F200C00, 0x19000000), ("FLAGM: rmif", 0xFFE07C10, 0xBA000400), ("FLAGM: setf", 0xFFFFBC1F, 0x3A00080D),
         ("FLAGM: cfinv", 0xFFFFFFFF, 0xD500401F), ("FLAGM2: xaflag", 0xFFFFFFFF, 0xD500403F), ("FLAGM2: axflag", 0xFFFFFFFF, 0xD500405F),
         ("JSCVT: fjcvtzs", 0xFFFFFC00, 0x1E7E0000), ("FRINTTS: frint32, frint64", 0xFFBE7C00, 0x1E284000), ("SB: sb", 0xFFFFFFFF, 0xD50330FF),
         ("FCMA: fcmla", 0xBF20E400, 0x2E00C400), ("FCMA: fcadd", 0xBF20EC00, 0x2E00E400), ("FHM: fmlal, fmlsl", 0xBF60FC00, 0x0E20EC00),
         ("I8MM: smmla, ummla", 0xDFE0F400, 0x4E80A400), ("I8MM: usdot", 0xBFE0FC00, 0x0E809C00), ("BF16: bfdot", 0xBFE0FC00, 0x2E40FC00)]


def slices(data):
    """where each architecture's part begins"""
    if struct.unpack_from(">I", data)[0] != 0xCAFEBABE:
        return [0]
    count = struct.unpack_from(">I", data, 4)[0]
    return [struct.unpack_from(">5I", data, 8 + 20 * k)[2] for k in range(count)]


def instructions(data, start):
    """where in the file each section with nothing but instructions begins and ends"""
    magic, cpu, _, _, commands = struct.unpack_from("<5I", data, start)
    if magic != 0xFEEDFACF or cpu != ARM64:
        return
    at = start + 32
    for _ in range(commands):
        command, size = struct.unpack_from("<2I", data, at)
        if command == 0x19:                     # LC_SEGMENT_64
            for k in range(struct.unpack_from("<I", data, at + 64)[0]):
                section = at + 72 + 80 * k
                length, = struct.unpack_from("<Q", data, section + 40)
                offset, _, _, _, flags = struct.unpack_from("<5I", data, section + 48)
                if flags & 0x80000000:
                    yield start + offset, start + offset + (length & ~3)
        at += size


def plain(data, start, pi):
    if struct.unpack_from("<I", data, start + 8)[0] & 0xFFFFFF != ARM64E:
        return 0
    changed = 0
    for begin, end in instructions(data, start):
        words = array.array("I", bytes(data[begin:end]))
        for k, word in enumerate(words):
            new = plain_one(word) if pi else RETURNS.get(word)
            if new is not None:
                words[k] = new
                changed += 1
        data[begin:end] = words.tobytes()
    return changed


def lacking(data, start):
    words = set()
    for begin, end in instructions(data, start):
        words.update(array.array("I", bytes(data[begin:end])))
    return sorted({name for name, mask, value in LACKS for word in words if word & mask == value})


PI = sys.argv[1:2] == ["--pi"]
for path in sys.argv[2 if PI else 1:]:
    with open(path, "rb") as file:
        contents = bytearray(file.read())
    missing = sorted({name for start in slices(contents) for name in lacking(contents, start)})
    if missing:
        sys.exit(f"{path}: has instructions that a Cortex-A76 has not ({'; '.join(missing)})")
    count = sum(plain(contents, start, PI) for start in slices(contents))
    with open(path, "r+b") as file:
        file.write(contents)
    print(f"{path}: {count} instructions that sign or check {'pointers' if PI else 'return addresses'} are plain ones")
