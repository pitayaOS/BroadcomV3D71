#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""joined.py <folder of V3DLISTS>...: passes that are drawn as one job, as a real V3D reads their lists. For each job whose binner's list goes on in that of another pass:

- every kind of command that sets something, and that counts for more than one draw, is told anew behind the way into the next pass, before its first draw: what is not is a leftover of the pass before.
  Those that Mesa tells at the start of each job have to be there at all
- the list starts the binner once and ends with one FLUSH, and no clip window goes past the frame
- both lists have the same frame and the same tiles; the groups of tiles are in the frame, none is there twice; what the tiles take of the GPU's memory for them fits in it, and no two colours overlap

The V3D in software sorts no tiles and starts each job with everything at zero, so it does not see most of this. Files of other jobs are looked at likewise, but for the first point."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import lists  # noqa: E402

DRAWS = {"VERTEX_ARRAY_PRIMS", "VERTEX_ARRAY_INSTANCED_PRIMS", "INDEXED_PRIM_LIST", "INDEXED_INSTANCED_PRIM_LIST"}
# of which nothing is asked: what is no setting, what counts for one draw and is told before it, and what only counts if another command says so (then it is looked at below)
PLAIN = DRAWS | {"BRANCH", "NOP", "FLUSH", "FLUSH_VCD_CACHE", "START_TILE_BINNING", "NUMBER_OF_LAYERS", "TILE_BINNING_MODE_CFG", "BASE_VERTEX_BASE_INSTANCE", "INDEX_BUFFER_SETUP"}
HALVES = {"BLEND_CFG": ("BLEND_ENABLES", 1, 0xFF), "STENCIL_CFG": ("CFG_BITS", 3, 1 << 2), "DEPTH_OFFSET": ("CFG_BITS", 1, 1 << 3), "DEPTH_BOUNDS_TEST_LIMITS": ("CFG_BITS", 1, 1 << 5)}
# What Mesa's v3dX(emit_state) and v3dv's draws tell the binner at the start of a job, whatever the program has set: there is no other value to fall back on behind the way into a next pass
MUST = {"CLIP_WINDOW", "CFG_BITS", "POINT_SIZE", "LINE_WIDTH", "TRANSFORM_FEEDBACK_SPECS", "CLIPPER_XY_SCALING", "CLIPPER_Z_SCALE_AND_OFFSET", "CLIPPER_Z_MIN_MAX_CLIPPING_PLANES", "VIEWPORT_OFFSET", "BLEND_ENABLES",
        "COLOR_WRITE_MASKS", "SAMPLE_STATE", "BLEND_CONSTANT_COLOR", "FLAT_SHADE_FLAGS", "NON_PERSPECTIVE_FLAGS", "CENTROID_FLAGS", "OCCLUSION_QUERY_COUNTER", "VCM_CACHE_SIZE", "GL_SHADER_STATE"}
FLAGS = ("FLAT_SHADE_FLAGS", "NON_PERSPECTIVE_FLAGS", "CENTROID_FLAGS")
MOST_GROUPS = 256


def most_bytes(tiles):
    """What V3D 7.1 has for the colours of a tile: 32 KB where the depth of its pixels takes no more than 8, else 16 (Mesa's v3d_choose_tile_size)"""
    return 32768 if tiles[0] * tiles[1] * 4 <= 8192 else 16384


def word(data, at, count=4):
    return int.from_bytes(data[at:at + count], "little")


def steps(memory, start, end, table):
    at, count = start, 0
    while at != end:
        count += 1
        first = memory.read(at, 1)
        if first is None or first[0] not in table or count > 2000000:
            yield at, "ERROR", b""
            return
        length, names = table[first[0]]
        data = memory.read(at, length)
        if data is None:
            yield at, "ERROR", b""
            return
        name = lists.named(names, data) or "?"
        yield at, name, data
        at = word(data, 1) if name == "BRANCH" else at + length


def kind(name):
    for flags in FLAGS:
        if name.endswith(flags):
            return flags
    return name.replace("_NO_GUARDBAND", "")


def binner(memory, start, end, table, start_bytes, says):
    told, parts, draws, begins, ends, frame, tiles = {}, 0, 0, 0, 0, None, None
    names = set()
    for at, name, data in steps(memory, start, end, table):
        if name == "ERROR":
            says(f"the binner's list goes wrong at {at:#x}")
            return None
        if name == "BRANCH":
            to = word(data, 1)
            before = memory.read(to - start_bytes, start_bytes)
            if before is not None and before[0] == table_number(table, "NUMBER_OF_LAYERS") and before[2] == table_number(table, "TILE_BINNING_MODE_CFG"):
                parts += 1
            continue
        if name == "START_TILE_BINNING":
            begins += 1
        if name == "FLUSH":
            ends += 1
        if name == "TILE_BINNING_MODE_CFG":
            frame = (word(data, 5, 2) + 1, word(data, 7, 2) + 1)
            tiles = (8 << (data[2] & 7), 8 << (data[2] >> 3 & 7))
        if name == "CLIP_WINDOW":
            left, top, wide, high = (word(data, n, 2) for n in (1, 3, 5, 7))
            if wide and high and (left + wide > frame[0] or top + high > frame[1]):
                says(f"a clip window of {left} {top} {wide} {high} goes past the frame of {frame}")
        if name in DRAWS:
            draws += 1
            for one in sorted(names | MUST):
                if one not in told:
                    says(f"draw {draws} of part {parts} has no {one}")
                    continue
                if one in HALVES:
                    by, byte, bits = HALVES[one]
                    if told.get(by, (0, b"\0" * 8))[1][byte] & bits == 0:
                        continue
                if told[one][0] != parts:
                    says(f"draw {draws} of part {parts} has {one} of part {told[one][0]}: {told[one][1].hex()}")
            continue
        if name not in PLAIN:
            names.add(kind(name))
            told[kind(name)] = (parts, data)
    if begins != 1 or ends != 1:
        says(f"{begins} starts and {ends} ends of the binner")
    return parts + 1, draws, frame, tiles


def table_number(table, name):
    for number, (_, names) in table.items():
        if name in names.values():
            return number
    raise KeyError(name)


def renderer(memory, start, end, table, frame, tiles, says):
    groups, named, colours, base = [], None, [], None
    size = None
    for at, name, data in steps(memory, start, end, table):
        if name == "ERROR":
            says(f"the renderer's list goes wrong at {at:#x}")
            return 0
        if name == "TILE_RENDERING_MODE_CFG_COMMON":
            size = (word(data, 2, 2), word(data, 4, 2))
            own = (8 << (data[7] >> 4 & 7), 8 << (word(data, 7, 2) >> 7 & 7))
            if frame is not None and (size != frame or own != tiles):
                says(f"the renderer has a frame of {size} in tiles of {own}, the binner one of {frame} in {tiles}")
            tiles = own
        if name == "TILE_RENDERING_MODE_CFG_RENDER_TARGET_PART1":
            bits = word(data, 1, 4)
            at_ = (bits >> 7) & 0x7FF
            stride = ((bits >> 18) & 0x7F) + 1
            if stride > 1:
                colours.append((at_ * 64, at_ * 64 + tiles[1] * stride * 8))  # a base in 64 bytes, a stride in 16 bytes for two lines
        if name == "MULTICORE_RENDERING_TILE_LIST_SET_BASE":
            base = word(data, 1) & ~0x3F
        if name == "MULTICORE_RENDERING_SUPERTILE_CFG":
            wide, high, across, down = data[1] + 1, data[2] + 1, data[3], data[4]
            inTiles = (word(data, 5, 2) & 0xFFF, word(data, 6, 2) >> 4)
            named = (across, down)
            want = ((size[0] + tiles[0] - 1) // tiles[0], (size[1] + tiles[1] - 1) // tiles[1])
            if inTiles != want or across * down > MOST_GROUPS or across != (want[0] + wide - 1) // wide or down != (want[1] + high - 1) // high:
                says(f"groups of {wide} x {high}: {across} x {down} of them in {inTiles} tiles, where the frame has {want}")
        if name == "SUPERTILE_COORDINATES":
            groups.append((data[1], data[2]))
    if len(set(groups)) != len(groups):
        says("a group of tiles is there twice")
    if any(x >= named[0] or y >= named[1] for x, y in groups):
        says("a group of tiles outside of the frame")
    if not groups:
        says("no group of tiles at all")
    colours.sort()
    for (_, last), (first, _) in zip(colours, colours[1:]):
        if last > first:
            says("two colours overlap in the tile")
    if colours and colours[-1][1] > most_bytes(tiles):
        says(f"the colours of a tile take {colours[-1][1]} bytes")
    return len(groups)


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    table, wrong, jobs, joined, passes, most = lists.commands(), 0, 0, 0, 0, 0
    start_bytes = sum(length for length, names in table.values() for name in names.values() if name in ("NUMBER_OF_LAYERS", "TILE_BINNING_MODE_CFG", "FLUSH_VCD_CACHE", "OCCLUSION_QUERY_COUNTER", "START_TILE_BINNING"))
    for folder in sys.argv[1:]:
        for file in sorted(os.listdir(folder)):
            first, *rest = [line for line in open(os.path.join(folder, file)).read().split("\n") if not line.startswith("#")]
            pieces = [(int(line.split()[0][1:], 16), bytes.fromhex("".join(line.split()[1:]))) for line in rest if line.startswith("@")]
            ends = [int(w, 16) for w in first.split()]
            if len(ends) != 4 or ends[2] == ends[3]:
                continue
            jobs += 1
            memory = lists.Memory(pieces)
            said = []
            got = binner(memory, ends[0], ends[1], table, start_bytes, said.append)
            if got is None:
                got = (0, 0, None, None)
            groups = renderer(memory, ends[2], ends[3], table, got[2], got[3], said.append)
            joined += got[0] > 1
            passes += got[0] if got[0] > 1 else 0
            most = max(most, got[0])
            for line in dict.fromkeys(said):
                print(f"{folder}/{file} ({got[0]} passes, {got[1]} draws, {groups} groups): {line}")
            wrong += bool(said)
    print(f"joined: {jobs} jobs, {joined} of them of several passes, {passes} passes in these, at most {most} in one: {wrong} wrong")
    sys.exit(wrong != 0 or joined == 0)


if __name__ == "__main__":
    main()
