#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""drawjobs.py <folder of jobs> <folder of this Mac's pictures> [<scene>...]: draws recorded jobs without a GPU and compares the pictures.

The jobs are those of tools/scenes.m through the plug-in, the pictures those of `build/scenes --system`; both folders have scenes.txt. For every
draw that a job's list for the binner has, branches and all, this takes what the GPU would take, out of the job's memory alone: the indices, the
attributes of each vertex by its number and its instance's, with the base numbers of the draw, and the programs with their uniforms. The programs
for sorting and for drawing run in build/qpu-run. Of what they give the triangles are filled here, with depth, culling and colours, and the
pictures have to be this Mac's. So everything between a program's call and the corners of a triangle is asked, but it is asked of what this file
and tools/qpu-run.c take a V3D to do: that the base instance counts for an attribute that steps by instance is one of those things, and
that it counts for a draw of one instance without indices too, which Mesa's driver for Vulkan has so (v3dvx_cmd_buffer.c).

Knows what the scenes "tessellation" need and says so if it meets something else: colours that a fragment function hands on as they come
(their names are in FRAGMENTS), triangles, one sample, no blending. A pixel may differ by 1 of 255 and by 0.0003 of depth, as in tools/linux-gpu.sh;
more than that in more than MOST pixels of a picture fails; so many may be slivers that a GPU rounds in its own way. (Of draws by chance, one pixel in 64.)

The scenes "floats" are the other way round: their fragment functions sample, and each draws over its whole picture. There the program for drawing
runs in build/qpu-run for each pixel, and its numbers have to be this Mac's, as near as <scene>.colour0.raw.numbers says. (Of "mixvertex" the vertex
program is what samples: that goes the first way.) What qpu-run has no texture unit for is said and counted, and is no failure: 16-bit floats and
depths, comparisons, whatever the GPU mixes by itself.

drawjobs.py --stores <folder of jobs> <folder of this Mac's pictures> <scene>...: instead, what the vertex functions store in buffers."""
import array
import math
import os
import struct
import subprocess
import sys
import tempfile
from concurrent.futures import ProcessPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True
import lists  # noqa: E402

RUN = os.path.join(lists.ROOT, "build/qpu-run")
SIDE, MOST = 128, 8
CLEAR = (0.1, 0.1, 0.2, 1)
IN, OUT = 0xE0000000, 0xF0000000  # where a job has nothing


def colour_of(v):
    return v[:3] + [1 if len(v) < 4 else v[3]]


def numbers_of(v):  # tools/scenes.metal, patch_painted
    return [v[0] * 14 / 255, (v[1] * 30 + v[2] * 7) / 255, v[4] * 14 / 255, (55 + v[3] * 40) / 255]


def placed_numbers(v):  # ids, perhaps two planes, the primitive
    if len(v) == 7 and min(v[5:]) < 0:
        return None
    return numbers_of(v[:5])


def placed_only(v):  # the primitive, perhaps two planes
    return None if len(v) == 3 and min(v[1:]) < 0 else [v[0] * 14 / 255, 0, 0, 1]


def placed_places(v):  # the primitive, the layer, the viewport
    return [v[0] * 14 / 255, v[1] * 100 / 255, v[2] * 100 / 255, 1]


def corner_both(v):  # tools/scenes.metal: the colour, then the place in the triangle, of which there are two numbers: with the perspective, and without it
    return [v[4], v[7], v[2], v[0] / 2 + (1 - v[6] - v[7]) / 2]


FRAGMENTS = {"patch_colour": colour_of, "scene_colour": colour_of, "patch_numbers": numbers_of, "divided_numbers": numbers_of, "placed_numbers": placed_numbers,
             "placed_only": placed_only, "placed_places": placed_places, "placed_colour": colour_of,
             "corner_colour": lambda v: [v[4], v[5], 1 - v[4] - v[5], v[0]], "corner_linear": lambda v: [v[0], v[1], 1 - v[0] - v[1], 1],
             "corner_first": lambda v: [v[4], v[0], 1, 1], "corner_both": corner_both}
WHOLE = {"patch_numbers", "divided_numbers", "placed_numbers", "placed_only", "placed_places"}  # whose varyings are integers
TABLE = None


class Unknown(Exception):
    """The job has something that this file does not draw, or that no GPU could"""


class Job:
    def __init__(self, path):
        self.text = [line for line in open(path).read().split("\n") if line.startswith(("@", "span "))]
        first = open(path).readline()
        self.patch = max((int(line.split(".")[-1]) for line in open(path) if line.startswith("# gpu ")), default=7)  # a 7.1.10 has two bits more for each program in a shader record
        self.names = [line.split()[2:4] for line in open(path) if line.startswith("draw ")]
        self.start, self.end = (int(word, 16) for word in first.split()[:2])
        # memory that is not all zeros has a line of its bytes, and most has one of its length
        spans = [[int(word, 16) for word in line.split()[1:3]] for line in self.text if line.startswith("span ")]
        data = [(int(line.split()[0][1:], 16), bytes.fromhex("".join(line.split()[1:]))) for line in self.text if line[0] == "@"]
        for at, some in data:
            if not any(base <= at and at + len(some) <= base + length for base, length in spans):
                spans.append((at, len(some)))
                self.text.insert(0, f"span {at:x} {len(some):x}")
        self.pieces = [(at, bytearray(length)) for at, length in spans]
        for at, some in data:
            for base, piece in self.pieces:
                if base <= at and at + len(some) <= base + len(piece):
                    piece[at - base:at - base + len(some)] = some
        self.memory = lists.Memory(self.pieces)

    def read(self, at, count, what):
        data = self.memory.read(at, count)
        if data is None:
            raise Unknown(f"{what} at {at:#x} is not in the job's memory")
        return data


def draws(job):
    """What the binner would meet: a list of draws, each with the state that holds for it"""
    word = lambda data, n: int.from_bytes(data[n:n + 4], "little")
    at, state, found, steps, jumps = job.start, {"base": (0, 0)}, [], 0, 0
    while at != job.end:
        steps += 1
        first = job.memory.read(at, 1)
        if first is None or first[0] not in TABLE or steps > 1 << 20:
            raise Unknown(f"the list has no command at {at:#x}")
        length, names = TABLE[first[0]]
        data, before = job.read(at, length, "a command"), len(found)
        name = names.get(None) or names.get(data[1] & 15)
        at += length
        if name == "BRANCH":
            at = word(data, 1)
            jumps += 1
        elif name == "CFG_BITS":
            state["bits"] = int.from_bytes(data[1:4], "little")
        elif name == "CLIP_WINDOW":
            state["window"] = struct.unpack("<4H", data[1:9])
        elif name == "VIEWPORT_OFFSET":
            fine = [int.from_bytes(data[n:n + 4], "little") & 0x3FFFFF for n in (1, 5)]
            coarse = [int.from_bytes(data[n:n + 2], "little", signed=True) >> 6 for n in (3, 7)]
            state["offset"] = [f / 256 + 64 * c for f, c in zip(fine, coarse)]  # in pixels
        elif name == "GL_SHADER_STATE":
            state["record"] = (word(data, 1) & ~31, word(data, 1) & 31, len(found))
            state["number"] = state.get("number", -1) + 1
        elif name == "INDEX_BUFFER_SETUP":
            state["indices"] = (word(data, 1), word(data, 5))
        elif name == "BASE_VERTEX_BASE_INSTANCE":
            state["base"] = (int.from_bytes(data[1:5], "little", signed=True), word(data, 5))
        elif name in ("INDEXED_INSTANCED_PRIM_LIST", "INDEXED_PRIM_LIST"):
            many = name == "INDEXED_INSTANCED_PRIM_LIST"
            count, bytes_each, offset = word(data, 2) & 0x7FFFFFFF, 1 << (data[1] >> 6), word(data, 10 if many else 6)
            if offset + count * bytes_each > state["indices"][1]:
                raise Unknown("a draw reads indices behind the end that INDEX_BUFFER_SETUP says")
            raw = job.read(state["indices"][0] + offset, count * bytes_each, "a draw's indices")
            numbers = array.array({1: "B", 2: "H", 4: "I"}[bytes_each], raw)
            found.append(dict(state, mode=data[1] & 63, vertices=[n + state["base"][0] for n in numbers], instances=word(data, 6) if many else 1, first=state["base"][1]))
        elif name in ("VERTEX_ARRAY_PRIMS", "VERTEX_ARRAY_INSTANCED_PRIMS"):
            many = name == "VERTEX_ARRAY_INSTANCED_PRIMS"
            start = word(data, 10 if many else 6)
            found.append(dict(state, mode=data[1], vertices=range(start, start + word(data, 2)), instances=word(data, 6) if many else 1, first=state["base"][1]))
        elif name == "INDIRECT_VERTEX_ARRAY_INSTANCED_PRIMS":
            for n in range(word(data, 2)):
                count, instances, start, first = struct.unpack("<4I", job.read(word(data, 6) + 4 * data[10] * n, 16, "an indirect draw's counts"))
                found.append(dict(state, mode=data[1], vertices=range(start, start + count), instances=instances, first=first))
        elif name == "NON_PERSPECTIVE_FLAGS":
            low, some = 24 * (data[1] & 15), 24
            flags = state.get("linear", 0)
            for action, mask in ((data[1] >> 4 & 3, (1 << low) - 1), (data[1] >> 6, -1 << low + some)):
                flags = flags & ~mask if action == 1 else flags | mask if action == 2 else flags
            state["linear"] = flags & ~(((1 << some) - 1) << low) | int.from_bytes(data[2:5], "little") << low
        elif name == "ZERO_ALL_NON_PERSPECTIVE_FLAGS":
            state["linear"] = 0
        elif "PRIM" in name and name != "PRIM_COUNTS_FEEDBACK":
            raise Unknown(f"{name} is not known here")
        if len(found) != before:
            state["base"] = (0, 0)  # they are for the next draw alone, as Mesa has it (v3dx_draw.c)
    return found, jumps


def programs(job, draw):
    at, count, _ = draw["record"]
    data = job.read(at, 32 + 16 * count, "a shader record")
    word = lambda n: int.from_bytes(data[n:n + 4], "little")
    fetches = []
    for n in range(count):
        a = data[32 + 16 * n:48 + 16 * n]
        fetches.append({"at": int.from_bytes(a[0:4], "little"), "size": (a[4] & 3) or 4, "type": a[4] >> 2 & 7, "signed": a[4] >> 5 & 1, "normal": a[4] >> 6 & 1, "whole": a[4] >> 7, "sort": a[5] & 15, "draw": a[5] >> 4,
                        "divisor": a[6] | a[7] << 8, "stride": int.from_bytes(a[8:12], "little"), "last": int.from_bytes(a[12:16], "little")})
    given = lambda n: 8 * (data[n] & 15)
    # the numbers that the GPU gives itself come before the attributes: the instance's, the base instance, the vertex's
    bits = data[0] | data[1] << 8
    own = lambda first: [n for n, bit in ((2, first + 1), (1, first + 2), (0, first)) if bits >> bit & 1]
    return {"varyings": data[3], "sized": data[0] & 1, "fetches": fetches, "own": {"sort": own(2), "draw": own(7 if job.patch >= 10 else 5)}, "sort": (word(24) & ~7, word(28), word(24) >> 1 & 1, given(5) or given(4), given(4)),
            "draw": (word(16) & ~7, word(20), word(16) >> 1 & 1, given(7) or given(6), given(6))}


def fetched(job, a, index, values):
    """`values` words of an attribute's element, as the GPU puts them into the memory for vertices"""
    if index > a["last"] and a["stride"] != 0:  # (without a stride: the place that nothing uses, or the same for every vertex)
        raise Unknown(f"element {index} of an attribute that ends with {a['last']}")
    if a["type"] == 7:  # 10, 10, 10 and 2 bits
        word = int.from_bytes(job.read(a["at"] + index * a["stride"], 4, "an attribute"), "little")
        fields = [(word >> 10 * k & (1023 if k < 3 else 3), 10 if k < 3 else 2) for k in range(4)]
        fields = [(n - (1 << bits) if a["signed"] and n >> bits - 1 else n, bits) for n, bits in fields]
        return [struct.unpack("<I", struct.pack("<f", max(n / ((1 << bits - a["signed"]) - 1), -1) if a["normal"] else n))[0] for n, bits in fields][:values]
    width = {2: 4, 6: 4, 5: 2, 4: 1, 1: 2}.get(a["type"])
    if width is None:
        raise Unknown(f"an attribute of the type {a['type']}")
    data = job.read(a["at"] + index * a["stride"], width * a["size"], "an attribute")
    if width == 4:
        words = list(struct.unpack(f"<{a['size']}I", data))
    elif a["type"] == 1:
        words = [struct.unpack("<I", struct.pack("<f", n))[0] for n in struct.unpack(f"<{a['size']}e", data)]
    else:
        whole = struct.unpack(f"<{a['size']}{('bh' if a['signed'] else 'BH')[width - 1]}", data)
        most = (1 << 8 * width - a["signed"]) - 1
        words = [n & 0xFFFFFFFF if a["whole"] else struct.unpack("<I", struct.pack("<f", max(n / most, -1) if a["normal"] else n))[0] for n in whole]
    return (words + [0, 0, 0, 1 if a["type"] == 6 or a["whole"] else 0x3F800000][len(words):])[:values]


def run(job, path, group):
    """The two programs of the draws that share a shader record, for each vertex once. Returns {(vertex, instance): (sorted, drawn)}"""
    program = programs(job, group[0])
    keys = {}
    for draw in group:
        for n in range(draw["instances"]):
            for v in set(draw["vertices"]):
                keys.setdefault((v, draw["first"], n), len(keys))
    results = {}
    if not keys:
        return program, keys, None
    for which in ("sort", "draw"):
        code, uniforms, single, room, gives = program[which]
        words, memo = [], {}
        for v, first, n in keys:
            words += [(v, first, n)[k] for k in program["own"][which]]
            for k, a in enumerate(program["fetches"]):
                index = v if a["divisor"] == 0 else first + n // a["divisor"]
                if (k, index) not in memo:
                    memo[k, index] = fetched(job, a, index, a[which]) if a[which] else []
                words += memo[k, index]
        takes = len(words) // len(keys)
        if takes > room or gives == 0:
            raise Unknown(f"the record has room for {room} words of a vertex, and {takes} come in")
        name = f"{path}-{which}.txt"
        with open(name, "w") as f:
            f.write(f"vertices {len(keys)} {code:x} {uniforms:x} {single} {IN:x} {takes:x} {OUT:x} {gives:x}\n" + "\n".join(job.text) + "\n")
            for at, data in ((IN, struct.pack(f"<{len(words)}I", *words)), (OUT, struct.pack("<I", 0x7FC0DEAD) * (gives * len(keys)))):
                f.write(f"span {at:x} {len(data) or 1:x}\n@{at:x} {data.hex()}\n")
            f.write(f"stored out {OUT:x} {4 * gives * len(keys):x}\n")
        said = subprocess.run([RUN, "", name], capture_output=True, text=True, env=dict(os.environ, QPURUN_STRICT="1"))
        if said.returncode != 0:
            raise Unknown("qpu-run: " + (said.stdout + said.stderr).strip().split("\n")[0])
        results[which] = array.array("I", open(name + ".out.raw", "rb").read()), gives
        os.unlink(name)
        os.unlink(name + ".out.raw")
    return program, keys, results


def stores(jobs, pictures, scenes):
    """What the programs for sorting store, beside what this Mac's GPU stored of the same draws. (Fragment functions are not run, nor textures compared.)"""
    order, wrong = open(f"{jobs}/scenes.txt").read().split(), 0
    for scene in scenes:
        path, said = f"{jobs}/job-{order.index(scene):03d}.txt", []
        job = Job(path)
        wanted = [line.split()[1:4] for line in open(path) if line.startswith(("stored vbuffer", "stored found"))]
        job.text += [f"stored {name} {at} {count}" for name, at, count in wanted]
        with tempfile.TemporaryDirectory() as folder:
            try:
                for draw in draws(job)[0]:
                    if draw["mode"] & 15 == 4:
                        draw["vertices"] = draw["vertices"][:len(draw["vertices"]) // 3 * 3]  # whole triangles
                    run(job, f"{folder}/x", [draw])
                    for name, at, _ in wanted:  # the next draw goes on from there
                        data = open(f"{folder}/x-sort.txt.{name}.raw", "rb").read()
                        job.text += [f"@{at} {data.hex()}"]
                for name, _, _ in wanted:
                    ours, theirs = (open(f, "rb").read() for f in (f"{folder}/x-sort.txt.{name}.raw", f"{pictures}/{scene}.{name}.raw"))
                    count = min(len(ours), len(theirs))
                    far = sum(ours[n:n + 4] != theirs[n:n + 4] for n in range(0, count, 4))
                    said.append(f"{name} {'FAILED: ' + str(far) + ' of ' + str(count // 4) + ' words differ' if far else str(count // 4) + ' words alike'}")
            except Unknown as why:
                said.append(f"FAILED: {why}")
        wrong += any("FAILED" in part for part in said) or not said
        print(f"{scene}: {'; '.join(said) or 'FAILED: it stores nothing'}")
    return wrong


def number(word):
    return struct.unpack("<f", struct.pack("<I", word))[0]


def whole(word):
    return word - (1 << 32) if word >> 31 else word


class Picture:
    def __init__(self):
        self.depth = [1.0] * (SIDE * SIDE)
        self.colour = [CLEAR] * (SIDE * SIDE)
        self.triangles = self.shown = 0
        self.lines = False


PASSES = [lambda a, b: False, lambda a, b: a < b, lambda a, b: a == b, lambda a, b: a <= b, lambda a, b: a > b, lambda a, b: a != b, lambda a, b: a >= b, lambda a, b: True]


def clipped(name, count, k):
    """Whether varying `k` of `count` is a distance from a plane: a float among whole numbers"""
    return (name == "placed_numbers" and count == 7 and k > 4) or (name == "placed_only" and count == 3 and k > 0)


def corners(program, results, count, offset, integers):
    """`integers`: the fragment function's name if its varyings are whole numbers, or False. Of each vertex: None if it is nowhere, else where it is in 64ths of a pixel, its depth, 1/w, and its varyings; and which sides of the picture it lies beyond"""
    sort, ssize = results["sort"]
    draw, dsize = results["draw"]
    found = []
    shift = [round(64 * o) for o in offset]
    for i in range(count):
        s, d = sort[i * ssize:(i + 1) * ssize], draw[i * dsize:(i + 1) * dsize]
        x, y, z, w = (number(n) for n in s[:4])
        beyond = 63 if not math.isfinite(x + y + z + w) else (x > w) | (x < -w) << 1 | (y > w) << 2 | (y < -w) << 3 | (z > w) << 4 | (z < 0) << 5
        if d[0] != s[4] or d[1] != s[5]:
            raise Unknown("the program for sorting has a vertex at another place than the one for drawing")
        values = d[4 + program["sized"]:4 + program["sized"] + program["varyings"]]  # (a point's size is before them)
        values = [number(v) if not integers or clipped(integers, len(values), k) else whole(v) for k, v in enumerate(values)]
        found.append((whole(d[0]) + shift[0], whole(d[1]) + shift[1], number(d[2]), number(d[3]), values, beyond, w))
    return found


def put(picture, spot, bits, depth, colour):
    if (bits >> 22 & 3) == 1 and not 0 <= depth <= 1:
        return
    if not PASSES[bits >> 12 & 7](depth, picture.depth[spot]):
        return
    painted = colour()
    if painted is None:
        return
    if bits >> 15 & 1:
        picture.depth[spot] = depth
    picture.colour[spot] = painted
    picture.shown += 1


def fill(picture, bits, window, a, b, c, paint, linear):
    if a[5] & b[5] & c[5]:
        return
    if min(a[6], b[6], c[6]) <= 0:
        raise Unknown("a triangle that goes behind the eye")
    area = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
    if area == 0 and not bits >> 11 & 1:
        return
    forward = area != 0 and (area < 0) == bool(bits >> 2 & 1)  # this Mac draws the lines of a triangle without an area, unless what is seen from behind is left out
    if not bits >> (0 if forward else 1) & 1:
        return
    picture.triangles += 1
    if bits >> 11 & 1:
        picture.lines = True
        for p, q in ((a, b), (b, c), (c, a)):
            line(picture, bits, window, p, q, paint)
        return
    if area < 0:
        b, c, area = c, b, -area
    left, right = max(window[0], (min(a[0], b[0], c[0]) + 31) // 64), min(window[0] + window[2], (max(a[0], b[0], c[0]) - 32) // 64 + 1)
    top, bottom = max(window[1], (min(a[1], b[1], c[1]) + 31) // 64), min(window[1] + window[3], (max(a[1], b[1], c[1]) - 32) // 64 + 1)
    if left >= right or top >= bottom:
        return
    # the sides, each with what it is at a pixel's middle; a middle on a side counts if it is an upper or a left one
    sides = []
    for p, q in ((b, c), (c, a), (a, b)):
        dx, dy = q[0] - p[0], q[1] - p[1]
        sides.append((-dy, dx, p[0], p[1], 0 if dy < 0 or (dy == 0 and dx > 0) else 1))
    for y in range(top, bottom):
        for x in range(left, right):
            e = [sx * (64 * x + 32 - px) + sy * (64 * y + 32 - py) for sx, sy, px, py, _ in sides]
            if e[0] < sides[0][4] or e[1] < sides[1][4] or e[2] < sides[2][4]:
                continue
            u, v, t = (n / area for n in e)

            def colour():
                over = [k * p[3] for k, p in zip((u, v, t), (a, b, c))]
                total = sum(over)
                return paint([u * i + v * j + t * k if linear >> n & 1 else (over[0] * i + over[1] * j + over[2] * k) / total for n, (i, j, k) in enumerate(zip(a[4], b[4], c[4]))])
            # (three corners of one depth have it between them too, to the last bit: whether another triangle has the same decides which is seen)
            put(picture, y * SIDE + x, bits, a[2] if a[2] == b[2] == c[2] else u * a[2] + v * b[2] + t * c[2], colour)


def line(picture, bits, window, p, q, paint):
    """A pixel for each column, or each row, whose middle the line goes past"""
    steep = abs(q[1] - p[1]) > abs(q[0] - p[0])
    major = 1 if steep else 0
    if p[major] > q[major]:
        p, q = q, p
    if p[major] == q[major]:
        return
    for n in range((p[major] + 31) // 64, (q[major] - 32 + 63) // 64):
        t = (64 * n + 32 - p[major]) / (q[major] - p[major])
        other = math.floor((p[1 - major] + t * (q[1 - major] - p[1 - major])) / 64)
        x, y = (other, n) if steep else (n, other)
        if window[0] <= x < window[0] + window[2] and window[1] <= y < window[1] + window[3] and 0 <= x < SIDE and 0 <= y < SIDE:
            put(picture, y * SIDE + x, bits, p[2] + t * (q[2] - p[2]), lambda: paint([i + t * (j - i) for i, j in zip(p[4], q[4])]))


def drawn(path, scratch):
    job, picture = Job(path), Picture()
    found, jumps = draws(job)
    groups = {}
    for draw in found:
        groups.setdefault((draw["record"], draw["number"]), []).append(draw)
    picture.runs, picture.vertices, picture.jumps = len(found), 0, jumps
    for k, ((_, number_of), group) in enumerate(groups.items()):
        # a draw for each viewport has one line in the file
        fragment = job.names[min(number_of, len(job.names) - 1)][1] if len(set(n[1] for n in job.names)) > 1 else job.names[0][1]
        if fragment not in FRAGMENTS:
            raise Unknown(f"the fragment function {fragment}")
        program, keys, results = run(job, f"{scratch}-{k}", group)
        if results is None:
            continue
        picture.vertices += len(keys)
        at = corners(program, results, len(keys), group[0]["offset"], fragment in WHOLE and fragment)
        window = [min(n, SIDE) for n in group[0]["window"]]
        for draw in group:
            if draw["mode"] not in (0, 1, 4):
                raise Unknown(f"a draw of the kind {draw['mode']}")
            linear, paint = draw.get("linear", 0), FRAGMENTS[fragment]
            if draw["mode"] == 1 and linear & (1 << program["varyings"]) - 1 != (1 << program["varyings"]) - 1:
                raise Unknown("lines with the perspective")
            for n in range(draw["instances"]):
                own = [at[keys[v, draw["first"], n]] for v in draw["vertices"]]
                for i in range(0, len(own) // 3 * 3 if draw["mode"] == 4 else 0, 3):
                    fill(picture, draw["bits"], window, own[i], own[i + 1], own[i + 2], paint, linear)
                for i in range(0, len(own) // 2 * 2 if draw["mode"] == 1 else 0, 2):
                    picture.lines = True
                    line(picture, draw["bits"], window, own[i], own[i + 1], paint)
                for p in own if draw["mode"] == 0 else []:  # of one pixel each
                    put(picture, p[1] // 64 * SIDE + p[0] // 64, draw["bits"], p[2], lambda: paint(p[4]))
    return picture


def painted(path, scratch, side, more=""):
    """The numbers of a picture that one draw covers, by its fragment program. `more`: lines for tools/qpu-run.c, what the program gets from the vertices"""
    job = Job(path)
    found, _ = draws(job)
    if len(found) != 1:
        raise Unknown(f"{len(found)} draws and not one over the whole picture")
    record = job.read(found[0]["record"][0], 32, "a shader record")
    word = lambda n: int.from_bytes(record[n:n + 4], "little")
    name = f"{scratch}.txt"
    with open(name, "w") as f:
        f.write(f"pixels {side} {side} {word(8) & ~7:x} {word(12):x} {word(8) >> 1 & 1} {OUT:x}\n" + "\n".join(job.text) + "\n" + more)
        f.write(f"span {OUT:x} {16 * side * side:x}\nstored out {OUT:x} {16 * side * side:x}\n")
    said = subprocess.run([RUN, "", name], capture_output=True, text=True, env=dict(os.environ, QPURUN_STRICT="1"))
    if said.returncode != 0:
        raise Unknown("qpu-run: " + (said.stderr + said.stdout).strip().split("\n")[0].split(".txt: ")[-1])
    numbers = array.array("f", open(name + ".out.raw", "rb").read())
    os.unlink(name)
    os.unlink(name + ".out.raw")
    return numbers


# what qpu-run says of a sample that a V3D does by itself, and it does not
BEYOND = ("a texture of a type that is not written", "a sample of a kind that is not written", "a sample that mixes pixels", "a colour of a kind that is not written")


def compare_numbers(jobs, pictures, n, scene):
    """A picture of 32-bit floats. None: qpu-run cannot run it"""
    global SIDE, CLEAR
    side, path = 64, f"{jobs}/job-{n:03d}.txt"
    numbers = f"{pictures}/{scene}.colour0.raw.numbers"
    kind, apart, *_ = open(numbers).read().split() if os.path.exists(numbers) else ("bytes", 1)
    theirs = open(f"{pictures}/{scene}.colour0.raw", "rb").read()
    if kind != "f" or len(theirs) != 16 * side * side:
        return None, f"{scene}: not run: no picture of 32-bit floats"
    try:
        if Job(path).names[0][1] in FRAGMENTS:
            SIDE, CLEAR = side, (0, 0, 0, 1)
            ours = array.array("f", [v for pixel in drawn(path, f"{jobs}/drawn-{n:03d}").colour for v in pixel])
        else:
            ours = painted(path, f"{jobs}/painted-{n:03d}", side)
    except Unknown as why:
        beyond = any(what in str(why) for what in BEYOND)
        return None if beyond else False, f"{scene}{': not run' if beyond else ' FAILED'}: {why}"
    theirs = array.array("f", theirs)
    apart_by = [max(abs(a - b) if math.isfinite(a - b) else math.inf for a, b in zip(ours[i:i + 4], theirs[i:i + 4])) for i in range(0, len(theirs), 4)]
    far = [i for i, by in enumerate(apart_by) if by > float(apart)]
    first = f"; first at {far[0] % side} {far[0] // side}: {list(ours[4 * far[0]:4 * far[0] + 4])}, not {list(theirs[4 * far[0]:4 * far[0] + 4])}" if far else ""
    return not far, f"{scene}{' FAILED' if far else ''}: {len(far)} of {side * side} pixels differ by more than {apart}, at most {max(apart_by):.6f}{first}"


def compare(arguments):
    jobs, pictures, n, scene, layer = arguments
    path = f"{jobs}/job-{n:03d}{'-layer%d' % layer if layer else ''}.txt"
    name = scene + (f" layer {layer}" if layer else "")
    if not layer and os.path.exists(f"{pictures}/{scene}.colour0.raw") and not os.path.exists(f"{pictures}/{scene}.depth.raw"):
        return compare_numbers(jobs, pictures, n, scene)
    try:
        ours = drawn(path, f"{jobs}/drawn-{n:03d}-{layer}")
    except Unknown as why:
        return False, f"{name} FAILED: {why}"
    end = f"@{layer}" if os.path.exists(f"{pictures}/{scene}.colour0@{layer}.raw") else ""
    colour, depth = open(f"{pictures}/{scene}.colour0{end}.raw", "rb").read(), array.array("f", open(f"{pictures}/{scene}.depth{end}.raw", "rb").read())
    byte = lambda v: math.floor(min(max(v, 0), 1) * 255 + 0.5)
    mine = [(byte(b), byte(g), byte(r), byte(a)) for r, g, b, a in ours.colour]
    theirs = list(zip(*[iter(colour)] * 4))
    far, first, most, covered = 0, None, 0, sum(d != 1 for d in depth)

    def near(p, q, i, k, colours, depths):
        return max(abs(m - n) for m, n in zip(p[i][0], q[k][0])) <= colours and abs(p[i][1] - q[k][1]) <= depths
    here, there = list(zip(mine, ours.depth)), list(zip(theirs, depth))
    for i in range(SIDE * SIDE):
        if near(here, there, i, i, 1, 0.0003):
            most = max(most, abs(ours.depth[i] - depth[i]))
            continue
        if ours.lines:
            # which of two pixels a line takes that goes between them, and whether it takes the one it ends in, is each GPU's own rule: one beside it will do
            around = [n * SIDE + k for n in range(max(i // SIDE - 1, 0), min(i // SIDE + 2, SIDE)) for k in range(max(i % SIDE - 1, 0), min(i % SIDE + 2, SIDE))]
            if all(p[i][1] == 1 or any(near(p, q, i, k, 12, 0.01) for k in around) for p, q in ((here, there), (there, here))):
                continue
        far += 1
        first = first or f"pixel {i % SIDE} {i // SIDE}: {mine[i]} {ours.depth[i]:.5f} here, {theirs[i]} {depth[i]:.5f} on this Mac"
    empty = covered == 0 and ours.shown == 0
    # draws by chance have many small triangles over each other: their corners lie in 64ths of a pixel here, and finer on this Mac
    good = far <= (max(MOST, covered // 64) if scene.startswith("diced") else MOST) and (covered > 0 and ours.shown > 0 or empty and scene.startswith("diced"))
    return good, (f"{name}{'' if good else ' FAILED'}: {ours.runs} draws of instances, {ours.vertices} vertices, {ours.triangles} triangles{' as lines' if ours.lines else ''}; "
                  + f"{covered} pixels, {far} of them others" + (f" ({first})" if first else f", depths within {most:.1e}"))


def main():
    global TABLE
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    TABLE = lists.commands()
    if sys.argv[1] == "--stores":
        sys.exit(min(stores(sys.argv[2], sys.argv[3], sys.argv[4:]), 1))
    jobs, pictures, *wanted = sys.argv[1:]
    scenes = open(f"{pictures}/scenes.txt").read().split()
    work = []
    for n, scene in enumerate(scenes):
        if not wanted or scene in wanted:
            work.append((jobs, pictures, n, scene, 0))
            if os.path.exists(f"{pictures}/{scene}.colour0@1.raw"):
                work.append((jobs, pictures, n, scene, 1))
    wrong = beyond = 0
    with ProcessPoolExecutor(int(os.environ.get("JOBS", "3")), initializer=start) as pool:
        for good, text in pool.map(compare, work):
            wrong += good is False
            beyond += good is None
            print(text, flush=True)
    print(f"drawjobs.py: {len(work)} pictures of {len(scenes) if not wanted else len(wanted)} scenes, {wrong} FAILED" + (f", {beyond} not run" if beyond else "") if wrong or len(work) == beyond else
          f"drawjobs.py: {len(work) - beyond} pictures, all as this Mac draws them" + (f"; {beyond} more not run" if beyond else ""))
    sys.exit(wrong != 0 or len(work) == beyond)


def start():
    global TABLE
    TABLE = lists.commands()


if __name__ == "__main__":
    main()
