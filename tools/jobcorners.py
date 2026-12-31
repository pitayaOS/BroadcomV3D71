#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""jobcorners.py <folder> <out.json>: the corners of all draws of pictures that were told with the word "jobs" (BroadcomV3D71Told.h): <folder> has the files picture-<process>-<picture>-<job>.txt and the log's
lines as lines.txt. It walks each job's list for the binner and lets the driver's own code follow the vertices, as -seesWhatIsCovered does. CORNERS=<out.json> of tools/recorded.py draws these
pictures again with them, so that a change of what the driver leaves out can be counted on what a program really drew.

Each draw whose reach the lines tell is compared with them, by the driver's code that told them: COVERED=<its BroadcomV3D71Covered.c>, if that is another than here. PATCH=7: the job files are of a V3D 7.1.7,
which has a shader record's numbers in other places than a 7.1.10. The file has, beside the corners, just the bytes that this took, so that it can be done again without the folder. It holds places on
somebody's screen: it stays out of the repository, as the folder does."""
import ctypes, json, os, re, struct, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__)); DRIVER = os.path.join(os.path.dirname(HERE), "BroadcomV3D71MTLDriver"); sys.path.insert(0, HERE)
import hiddenlists, lists  # noqa: E402
BOX = r"\((\d+), (\d+)\)-\((\d+), (\d+)\)"
Look = ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint32, ctypes.c_uint32)


class Reach(ctypes.Structure):  # struct BroadcomV3D71Reach
    _fields_ = [(n, ctypes.c_uint32) for n in ("record", "binInstructions", "vertexInstructions")] + [(n, ctypes.c_uint8) for n in ("attributes", "binOwn", "vertexOwn", "indexBytes")] \
        + [("strip", ctypes.c_bool), ("samples4", ctypes.c_bool), ("lines", ctypes.c_bool), ("covers", ctypes.c_uint8), ("afterReader", ctypes.c_bool)] + [(n, ctypes.c_uint16) for n in ("left", "top", "right", "bottom")] \
        + [("port", ctypes.c_float * 4)] + [(n, ctypes.c_uint32) for n in ("first", "count", "indices", "indicesEnd")] + [("baseVertex", ctypes.c_int32), ("baseInstance", ctypes.c_uint32), ("instances", ctypes.c_uint32)]


class Box(ctypes.Structure):
    _fields_ = [(n, ctypes.c_uint16) for n in ("left", "top", "right", "bottom")] + [("covers", ctypes.c_uint8), ("drawn", ctypes.c_bool)]


def library(work, covered):
    path = os.path.join(work, f"covered-{abs(hash(covered))}.dylib")
    subprocess.run(["xcrun", "clang", "-O2", "-dynamiclib", "-w", f'-DCOVERED="{covered}"', "-I" + DRIVER, "-I" + os.path.join(DRIVER, "mesa"), "-I" + os.path.join(HERE, "..", "compiler"), "-o", path, os.path.join(HERE, "jobcorners.c")], check=True)
    it = ctypes.CDLL(path); it.BroadcomV3D71ReachBytes.restype = ctypes.c_size_t
    if it.BroadcomV3D71ReachBytes() != ctypes.sizeof(Reach): sys.exit("jobcorners: struct BroadcomV3D71Reach is another than the one here")
    return it


def told(path):
    """{picture: {job: [what the lines say of each draw]}}"""
    pictures = {}
    for line in open(path, errors="replace"):
        m = re.search(r"v3dpicture (\d+)\.\d+ (P(\d+).*)", line)
        if not m: continue
        jobs, text, n = pictures.setdefault(int(m[1]), {}), m[2], int(m[3])
        if re.match(r"P\d+: into ", text): jobs[n] = []
        m = re.search(r"(?:instructions, \d+ lookups(.*?)|not known yet); (\d+) vertices x (\d+); (?:reaches|may reach all of) (nothing|" + BOX + r")(?:, covers within " + BOX + r")? window " + BOX + "; samples", text)
        if m and re.match(r"P\d+ d\d+: ", text):
            numbers = lambda k: [int(x) for x in m.groups()[k:k + 4]] if m.groups()[k] else None
            jobs[n].append(dict(opaque="opaque" in (m[1] or ""), vertices=int(m[2]), instances=int(m[3]), reach=numbers(4), covers=numbers(8), window=numbers(12)))
    return pictures


class Job:
    """A job's file, but for pieces of more than 300 KB: those are pictures"""
    def __init__(self, path):
        self.pieces, self.read_bytes = [], {}
        with open(path) as f:
            self.ends = [int(w, 16) for w in f.readline().split()]
            for line in f:
                if line.startswith("@") and len(line) < 620000:
                    at, *rest = line.split(); data = bytes.fromhex("".join(rest)); self.pieces.append((int(at[1:], 16), data, ctypes.create_string_buffer(data, len(data))))
        self.look = Look(self.seen)

    def seen(self, _, address, count):
        for at, data, held in self.pieces:
            if at <= address and address + count <= at + len(data):
                self.read_bytes[address] = max(self.read_bytes.get(address, 0), count)
                return ctypes.addressof(held) + address - at
        return None

    def read(self, address, count):
        return next((data[address - at:address - at + count] for at, data, _ in self.pieces if at <= address and address + count <= at + len(data)), None)


def lengths(job, code):
    """How many instructions a program may have: it ends two after one that switches threads"""
    words = [job.read((code & ~7) + 8 * n, 8) for n in range(400)]
    words = words[:words.index(None)] if None in words else words
    return [n + 3 for n, w in enumerate(words) if int.from_bytes(w, "little") >> 53 & 31 in (1, 3, 5, 7, 9, 11, 13)] or [min(len(words), 64)]


def reach_of(job, draw, said, table, later):
    command, base, _, state, _ = draw
    word = lambda d, k, c=4: int.from_bytes(d[k:k + c], "little")
    name, shader = lists.named(table[command[0]][1], command), word(state["GL_SHADER_STATE"], 1)
    indexed, instanced = name.startswith("INDEXED"), "INSTANCED" in name
    r = Reach(record=shader & ~31, attributes=shader & 31, instances=1, strip=(command[1] & 15) == 5, covers=int(said["opaque"]))
    r.left, r.top, r.right, r.bottom = said["window"]
    bits = word(job.read(r.record, 2), 0, 2)
    own = lambda vertex, instance, first: (bits >> instance & 1) | (bits >> first & 1) << 1 | (bits >> vertex & 1) << 2
    r.binOwn, r.vertexOwn = own(2, 3, 4), own(7, 8, 9) if later else own(5, 6, 7)
    middle = [(word(state["VIEWPORT_OFFSET"], k) & 0x3fffff) / 256 + 64 * (((word(state["VIEWPORT_OFFSET"], k + 2, 2) >> 6) ^ 512) - 512) for k in (1, 5)]
    half = [abs(x) / 64 for x in struct.unpack("<ff", state["CLIPPER_XY_SCALING"][1:9])]
    r.port[:] = [middle[0] - half[0], middle[1] - half[1], 2 * half[0], 2 * half[1]]
    if indexed:
        start = word(state["INDEX_BUFFER_SETUP"], 1)
        r.indexBytes, r.count = 1 << (command[1] >> 6), word(command, 2) & 0x7fffffff
        r.indices, r.indicesEnd = start + word(command, 10 if instanced else 6), start + word(state["INDEX_BUFFER_SETUP"], 5)
    else: r.count, r.first = word(command, 2), word(command, 10 if instanced else 6)
    if base is not None: r.baseVertex, r.baseInstance = int.from_bytes(base[1:5], "little", signed=True), word(base, 5)
    return r, middle


def around(boxes, covers):
    some = [b for b in boxes if (b.covers != 0) == covers and b.left < b.right and b.top < b.bottom]
    return [min(b.left for b in some), min(b.top for b in some), max(b.right for b in some), max(b.bottom for b in some)] if some else None


def main():
    if len(sys.argv) != 3: sys.exit(__doc__)
    folder, out = sys.argv[1:]
    table, pictures, later = lists.commands(), told(os.path.join(folder, "lines.txt")), os.environ.get("PATCH", "10") != "7"
    jobs, other, compared, known, draws_in_all = [], [], 0, 0, 0
    with tempfile.TemporaryDirectory() as work:
        own = os.path.join(DRIVER, "BroadcomV3D71Covered.c")
        ours, theirs = library(work, own), library(work, os.path.abspath(os.environ.get("COVERED", own)))
        for name in sorted(os.listdir(folder)):
            m = re.match(r"picture-\d+-(\d+)-(\d+)\.txt$", name)
            said = pictures.get(int(m[1]), {}).get(int(m[2])) if m else None
            if said is None: continue
            job, wrong = Job(os.path.join(folder, name)), []
            draws = hiddenlists.walk(job, job.ends[0], job.ends[1], table, wrong.append)[0]
            if len(draws) != len(said): other.append(f"{name}: {len(draws)} draws in its list, and {len(said)} are told"); continue
            got = []
            for draw, s in zip(draws, said):
                r, middle = reach_of(job, draw, s, table, later); corners = (ctypes.c_int32 * (3 * 4096))(); many = 0
                record = job.read(r.record, 32)
                for r.binInstructions in lengths(job, int.from_bytes(record[24:28], "little")):
                    for r.vertexInstructions in lengths(job, int.from_bytes(record[16:20], "little")):
                        many = many or (ours.BroadcomV3D71JobCorners(ctypes.byref(r), job.look, None, corners, 4096) if s["instances"] == 1 else 0)
                        if many: break
                    if many: break
                if many and r.count <= 64:
                    boxes = (Box * 256)(); found = theirs.BroadcomV3D71Boxes(ctypes.byref(r), job.look, None, boxes, 256); compared += 1
                    if around(boxes[:found], False) != s["reach"] or (s["opaque"] and around(boxes[:found], True) != s["covers"]): other.append(f"{name}, draw {len(got)}: {around(boxes[:found], False)}, and told {s['reach']}")
                known += many > 0
                got.append(dict(strip=bool(r.strip), corners=[[corners[3 * k] + round(64 * middle[0]), corners[3 * k + 1] + round(64 * middle[1]), corners[3 * k + 2]] for k in range(many)] or None))
            draws_in_all += len(got)
            jobs.append(dict(picture=int(m[1]), job=int(m[2]), ends=job.ends, draws=got, memory={f"{a:x}": job.read(a, n).hex() for a, n in sorted(job.read_bytes.items())}))
    with open(out, "w") as f: json.dump(dict(jobs=jobs), f, separators=(",", ":"))
    for line in other[:12]: print("jobcorners:", line)
    lacks = sorted((p, n) for p, all in pictures.items() for n, d in all.items() if d and not any(j["picture"] == p and j["job"] == n for j in jobs))
    print(f"jobcorners: {len(jobs)} jobs, {draws_in_all} draws, the corners of {known}; {compared} compared with the lines, {len(other)} are not as those say; {len(lacks)} jobs are told and have no file" + (f", as {lacks[0][0]}-{lacks[0][1]:02}" if lacks else ""))
    sys.exit(bool(other))


if __name__ == "__main__":
    main()
