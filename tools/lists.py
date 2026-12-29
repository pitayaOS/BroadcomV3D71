#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""lists.py <dump>... | --scenes: names the GPU's commands in a job's two lists, one a line, with their bytes.

A dump is what tools/mtlprobe writes with --lists <file>, and what every job writes into the folder that V3DLISTS names in the
environment: a line "bin-start bin-end render-start render-end", then a line "@address bytes" for each piece of the job's memory,
all hexadecimal. A draw's shader record is read too: where its programs and their uniforms are. --scenes reads the scenes that the kext draws at start from
BroadcomV3D71/V3DScenes.cpp, which are known to draw on a Pi: a new encoder's lists can be compared with them.

The commands' numbers and lengths come from Mesa's packers in BroadcomV3D71MTLDriver/mesa. A byte that is no command, or a list
that does not end where it should, is an error: the GPU would stop there, or run on."""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HEADER = os.path.join(ROOT, "BroadcomV3D71MTLDriver/mesa/cle/v3d_packet_v71_pack.h")
SCENES = os.path.join(ROOT, "BroadcomV3D71/V3DScenes.cpp")
SUB_LIST = "START_ADDRESS_OF_GENERIC_TILE_LIST"


def commands():
    """{opcode: (length, {sub id or None: name})}"""
    text = open(HEADER).read()
    lengths = {name: int(n) for name, n in re.findall(r"#define V3D71_(\w+)_length\s+(\d+)", text)}
    found = {}
    for name, opcode in re.findall(r"#define V3D71_(\w+)_opcode\s+(\d+)", text):
        header = re.search(rf"#define V3D71_{name}_header\s*\\\n((?:.*\\\n)*.*)", text)[1]
        sub = re.search(r"\.sub_id\s*=\s*(\d+)", header)
        length, names = found.setdefault(int(opcode), (lengths[name], {}))
        assert length == lengths[name], name
        names[int(sub[1]) if sub else None] = name
    return found


class Memory:
    """The pieces of a job's memory, each at its address of the GPU's"""

    def __init__(self, pieces):
        self.pieces = pieces

    def read(self, at, count):
        """`count` bytes from `at` on, or None if they are not all in one piece"""
        for base, data in self.pieces:
            if base <= at and at + count <= base + len(data):
                return data[at - base:at - base + count]
        return None


def record(memory, at, attributes, indent):
    """Prints what a draw's shader record says: where its programs and their uniforms are. Returns the number of errors."""
    data, errors = memory.read(at, 32 + 16 * attributes), 0
    if data is None:
        print(f"{indent}ERROR: the shader record at {at:#010x} with {attributes} attributes is not in the job's memory")
        return 1
    word = lambda n: int.from_bytes(data[n:n + 4], "little")
    for name, code, uniforms in (("fragments", 8, 12), ("drawing", 16, 20), ("sorting", 24, 28)):
        stream = memory.read(word(uniforms), 4)
        print(f"{indent}for {name}: program {word(code) & ~7:#010x}, uniforms {word(uniforms):#010x}")
        if word(code) & ~7 == 0 or stream is None:
            print(f"{indent}ERROR: no program, or its uniforms are not in the job's memory")
            errors += 1
    for n in range(attributes):
        a = data[32 + 16 * n:48 + 16 * n]
        every = int.from_bytes(a[6:8], "little")
        step = "a vertex" if every == 0 else "an instance" if every == 1 else f"{every} instances"
        print(f"{indent}attribute at {int.from_bytes(a[0:4], 'little'):#010x}, {step} every {int.from_bytes(a[8:12], 'little')} bytes, "
              f"{a[5] & 15} numbers for sorting, {a[5] >> 4} for drawing")
    return errors


def said(name, data):
    """What a draw's command says in numbers, for those whose numbers a picture depends on alone"""
    word = lambda n: int.from_bytes(data[n:n + 4], "little")
    if name == "BASE_VERTEX_BASE_INSTANCE":
        return f"  from vertex {int.from_bytes(data[1:5], 'little', signed=True)} and instance {word(5)} on"
    if name in ("INDEXED_INSTANCED_PRIM_LIST", "INDEXED_PRIM_LIST"):
        many = f"{word(6)} instances of " if name == "INDEXED_INSTANCED_PRIM_LIST" else ""
        return f"  {many}{word(2) & 0x7fffffff} indices of {8 << (data[1] >> 6)} bits, {word(10 if many else 6)} bytes into them"
    return ""


def named(names, data):
    """A command's name. (Of the kinds of one opcode the number has three bits or four: with three a colour's number begins in the fourth)"""
    return names.get(None) or names.get(data[1] & 0xf) or names.get(data[1] & 7)


def walk(memory, start, end, table, indent="  "):
    """Prints the commands from `start` to `end`, across branches. Returns the number of errors."""
    at, errors = start, 0
    while at != end:
        first = memory.read(at, 1)
        if first is None or first[0] not in table:
            print(f"{indent}{at:#010x}  ERROR: " + ("not in the job's memory" if first is None else f"{first[0]} is no command"))
            return errors + 1
        length, names = table[first[0]]
        data = memory.read(at, length)
        if data is None:
            print(f"{indent}{at:#010x}  ERROR: a command that runs out of the job's memory")
            return errors + 1
        name = named(names, data) or f"opcode {first[0]}, part {data[1] & 0xf}"
        print(f"{indent}{at:#010x}  {name:48} {data[1:].hex()}{said(name, data)}")
        if name == SUB_LIST:
            last = int.from_bytes(data[5:9], "little")
            errors += walk(memory, int.from_bytes(data[1:5], "little"), last, table, indent + "    ")
        if name == "GL_SHADER_STATE":
            word = int.from_bytes(data[1:5], "little")
            errors += record(memory, word & ~31, word & 31, indent + "    ")
        if name == "BRANCH":
            at = int.from_bytes(data[1:5], "little")
            continue
        if at < end < at + length:
            print(f"{indent}ERROR: the list ends at {end:#010x}, inside its last command")
            return errors + 1
        at += length
    return errors


def job(title, memory, bin_start, bin_end, render_start, render_end, table):
    print(f"{title}\n the binner's list")
    errors = walk(memory, bin_start, bin_end, table)
    print(" the renderer's list")
    return errors + walk(memory, render_start, render_end, table)


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    table, errors = commands(), 0
    for path in sys.argv[1:]:
        if path == "--scenes":
            text = open(SCENES).read()
            for name, words in re.findall(r"static const uint32_t (\w+)Image\[\] = \{(.*?)\};", text, re.S):
                image = b"".join(int(w, 16).to_bytes(4, "little") for w in re.findall(r"0x[0-9a-f]+", words))
                scene = re.search(rf"const V3DScene {name} = \{{(.*?)\}};", text, re.S)[1]
                field = lambda f: int(re.search(rf"\.{f} = (0x[0-9a-f]+)", scene)[1], 16)
                errors += job(f"scene {name}", Memory([(field("base"), image)]), field("binStart"), field("binEnd"), field("renderStart"),
                              field("renderEnd"), table)
        else:
            first, *rest = [line for line in open(path).read().split("\n") if not line.startswith("#")]  # "# why it failed"
            # a buffer of nothing but zeros is an address alone
            pieces = [(int(line.split()[0][1:], 16), bytes.fromhex("".join(line.split()[1:]))) for line in rest if line.startswith("@")]
            errors += job(path, Memory(pieces), *(int(word, 16) for word in first.split()), table)
    sys.exit(errors != 0)


if __name__ == "__main__":
    main()
