# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""softscenes.py <folder> [<list of what is known> [finer]]: the pictures of <folder>/ours against those of <folder>/mac, both from tools/scenes.m (tools/softscenes.sh). How near each has to be is
as in tools/linux-gpu.sh: 1 of 255 for most colours, and for numbers of other kinds what the file beside the picture says. Exit 0: all are."""
import os, re, struct, sys

work = sys.argv[1]
failed = {m[1]: m[2] for m in re.finditer(r"^scenes: (\S+): FAILED: (.*)$", open(work + "/ours.txt", errors="replace").read(), re.M)}


def small(bits, value):
    e, m = value >> bits, value & ((1 << bits) - 1)
    return m / (1 << bits) * 2 ** -14 if e == 0 else (1 + m / (1 << bits)) * 2.0 ** (e - 15)


def channels(form, data):
    """The numbers of each element, by the kind that tools/scenes.m names (kKinds)"""
    words = lambda letter: struct.unpack("<%d%s" % (len(data) // struct.calcsize(letter), letter), data)
    if form == "shared":    # and the step last
        return [[(w >> 9 * c & 511) * 2.0 ** ((w >> 27) - 24) for c in range(3)] + [2.0 ** ((w >> 27) - 24)] for w in words("I")]
    if form == "small":
        return [[small(6, w & 0x7ff), small(6, w >> 11 & 0x7ff), small(5, w >> 22)] for w in words("I")]
    if ":" not in form:
        return [[v] for v in words(form)]
    widths, out = [int(w) for w in form.split(":")], []
    for word in words("H" if sum(widths) == 16 else "I"):
        out.append([])
        for w in widths:
            out[-1].append(word & ((1 << w) - 1))
            word >>= w
    return out


def apart(form, e, g):
    if form == "shared":
        return max(abs(a - b) for a, b in zip(e[:3], g)) / max(e[3], g[3])
    return max((0 if a != a and b != b else 9e9) if a != a or b != b else 0 if a == b else abs(a - b) for a, b in zip(e, g))


def compared(name, file, a, b):
    """How many elements of how many are too far apart, the first of them, and how far the farthest is"""
    kind = f"{work}/mac/{file}.numbers"
    if len(a) != len(b):
        return len(a), len(a), 0, "another size"
    if a == b:
        return 0, len(a) // 4, 0, 0
    if os.path.exists(kind):
        form, allowed, *_ = open(kind).read().split()
    elif len(a) == 8 * 64 * 64 and "colour" in file:
        form, allowed = "e", 1 / 128 if name == "most16f" else 1 / 512
    else:
        if name in ("fetchfloats0",):     # 32-bit floats in a buffer, which has no file beside it that says so
            far = [abs(p[0] - q[0]) for p, q in zip(channels("f", a), channels("f", b))]
            wrong = [i for i, d in enumerate(far) if not d <= 1e-6]
            return len(wrong), len(far), wrong[0] if wrong else 0, max(far)
        form = "bytes"
        allowed = 2 if name in ("dual4", "most8", "centroid4", "centroidturns4") else 4 if name.startswith("bias") else 3 if name.startswith(("mix", "lodclamp")) else 1
    if form == "bytes":
        far = [max(abs(p - q) for p, q in zip(a[i:i + 4], b[i:i + 4])) for i in range(0, len(a), 4)]
    else:
        far = [apart(form, p, q) for p, q in zip(channels(form, a), channels(form, b))]
    wrong = [i for i, d in enumerate(far) if d > float(allowed)]
    return len(wrong), len(far), wrong[0] if wrong else 0, max(far)


def by_hand(name, data):
    """The scenes view<length><way>: a picture of 64 pixels of a viewport of up to 8190, whose colours are a plane. This Mac's GPU is up to 0.08 off there from 7680 on, so they are worked out here"""
    found = re.fullmatch(r"view(\d+)([xyvw])", name)
    if not found:
        return None
    length, way = int(found[1]), found[2]
    begins, half = -length * 0.75 if way in "xy" else 32 - length, struct.unpack("<%de" % (len(data) // 2), data)
    far = []
    for i in range(len(half) // 4):
        at = [i % 64 + 0.5, i // 64 + 0.5]
        along = way in "yw"
        u, v = ((at[k] - begins) / length if k == along else at[k] / 64 for k in (0, 1))
        wanted = (u, v, 0.25 + u / 2 + v / 4, 1) if u < 1 and v < 1 else (0, 0, 0, 1)      # (or the clear colour)
        far.append(max(abs(a - b) for a, b in zip(half[4 * i:4 * i + 4], wanted)))
    wrong = [i for i, d in enumerate(far) if d > 1 / 1024]
    return len(wrong), len(far), wrong[0] if wrong else 0, max(far)


# tools/softscenes-known.txt: "<pattern of a picture's name> <how many elements may be apart, or - if it is not drawn>: <why>", and "group <name>: <why it is left out>"
known, met = [], set()
if len(sys.argv) > 2:
    for line in open(sys.argv[2]):
        found = re.match(r"(?!group |#)(\S+) (\d+|-): (.+)", line)
        if found:
            known.append((found[1], found[2]))
finer = len(sys.argv) > 3  # the pictures of <folder>/finer too, whose corners are on 256ths of a pixel

same = wrong = corners = excused = 0
for file in sorted(f for f in os.listdir(work + "/mac") if f.endswith(".raw")):
    name, scene = file[:-4], file.split(".")[0]
    listed = next((k for k in known if re.fullmatch(k[0], name)), None)
    if not os.path.exists(f"{work}/ours/{file}"):
        if listed and listed[1] == "-":
            excused += 1
            met.add(listed)
            continue
        wrong += 1
        print(f"{name}: FAILED: {failed.get(scene, 'nothing drawn')[:200]}")
        continue
    ours = open(f"{work}/ours/{file}", "rb").read()
    count, of, first, most = by_hand(scene, ours) or compared(scene, file, open(f"{work}/mac/{file}", "rb").read(), ours)
    if count and finer and os.path.exists(f"{work}/finer/{file}"):
        now = compared(scene, file, open(f"{work}/mac/{file}", "rb").read(), open(f"{work}/finer/{file}", "rb").read())
        if now[0] == 0:
            corners += 1
            same += 1
            continue
        count, of, first, most = min((count, of, first, most), now)
    if count and listed and listed[1] != "-" and count <= int(listed[1]):
        excused += 1
        met.add(listed)
        continue
    same += count == 0
    wrong += count != 0
    if count:
        print(f"{name}: FAILED: {count} of {of} are apart, the first is number {first}, at most {most}" + (f"; it is known for {listed[1]} at most" if listed else ""))
names = [f[:-4] for f in os.listdir(work + "/mac") if f.endswith(".raw")]
for one in known:
    if one not in met and any(re.fullmatch(one[0], name) for name in names):
        wrong += 1
        print(f"{one[0]}: FAILED: it is right, and still in the list of what is known to differ")
print(f"{same} pictures as this Mac's, {corners} corners, {excused} known, {wrong} FAILED")
sys.exit(wrong != 0 or same + excused == 0)
