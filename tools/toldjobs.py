#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""For tools/toldjobs.sh, about the folder "told" (BroadcomV3D71Told.h, "jobs"):
toldjobs.py pixels <scenes> <folder>...    how many pieces of the pictures that tools/recorded.m filled its textures with are in the files of these folders
toldjobs.py makes <folder> <outside>       files that lie there already: ours, of some hours ago and older than a week, and what others put there, under names that are nearly or just like ours
toldjobs.py is <folder> <outside> <how> <log>    whether what had to go went and all else is as it was. <how>: room (too much was there), none (nothing may be written), old (only the old went), link (the
                                           folder is a link: nothing in it was touched)"""
import os, re, sys, time
HOUR, OURS, LARGE = 3600, 8, 50_000_000
STAY = ["notes.txt", "picture-6-1-00.txt~", "picture-6-1-.txt", "xpicture-6-1-00.txt", "picture-6-1-00.text", "holds-6-1-T1-4x4-115.raw.bak", "holds-6-1-4x4-115.raw", "picture-6-1-04.txt.new"]
OLD = ["picture-6-1-00.txt", "picture-6-1-05.txt.6-0.new", "holds-6-1-T1-4x4-115.raw"]


def mixed(v):
    v = (v ^ v >> 13) * 0x5bd1e995 & 0xffffffff
    return v ^ v >> 15


def pieces(scenes):
    """Of each texture of 4 bytes a pixel that is filled, some four pixels side by side: they stay together in the order in which the GPU has them too. As fill() of tools/recorded.m writes them"""
    found = set()
    for line in open(scenes):
        w = line.split()
        if w and w[0] == "TEXTURE" and w[4] == "80" and w[8] == "0":
            n, width, height, screen = int(w[1]), int(w[2]), int(w[3]), int(w[7])
            salt = 1000 + screen if screen >= 0 else n
            for y in range(1, height, 3):
                for x in range(4, width - 4, 20):  # (with two colours in them)
                    found.add(b"".join(mixed((k // 5) * 2654435761 % 2**32 ^ (y // 3) * 2654470197 % 2**32 ^ salt * 97).to_bytes(4, "little") for k in range(x, x + 4)))
    return found


def data_of(folder):
    for name in sorted(os.listdir(folder)):
        if name.endswith(".txt") and re.match(r"(picture|job)-", name):
            for line in open(os.path.join(folder, name)):
                if line.startswith("@"): yield bytes.fromhex("".join(line.split()[1:]))


def write(path, bytes_, age):
    with open(path, "wb") as f: f.truncate(bytes_)  # (nothing but its size is on the disk)
    os.utime(path, (time.time() - age,) * 2, follow_symlinks=False)


def state(folder):
    got = {}
    for name in os.listdir(folder):
        is_ = os.lstat(os.path.join(folder, name)); got[name] = (is_.st_mode, is_.st_size, int(is_.st_mtime))
    return got


def main():
    what = sys.argv[1] if len(sys.argv) > 1 else ""
    if what == "pixels":
        wanted = pieces(sys.argv[2])
        for folder in sys.argv[3:]:
            data = list(data_of(folder)); found = sum(any(p in d for d in data) for p in wanted)
            print(f"{found} of {len(wanted)} pieces of pictures in {sum(map(len, data)) / 1e6:.1f} MB of {folder.rstrip('/').split('/')[-1]}")
    elif what == "makes":
        folder, outside = sys.argv[2:]; os.makedirs(folder); os.makedirs(outside)
        for k in range(OURS): write(os.path.join(folder, f"picture-7-1-{k:02}.txt"), LARGE, (OURS - k) * HOUR)
        for name in OLD + STAY: write(os.path.join(folder, name), 1000, 8 * 24 * HOUR)
        write(os.path.join(outside, "precious"), 1000, 9 * 24 * HOUR); write(os.path.join(outside, "picture-6-1-09.txt"), 1000, 9 * 24 * HOUR)
        os.mkdir(os.path.join(folder, "picture-6-1-02.txt")); os.symlink(os.path.join(outside, "precious"), os.path.join(folder, "picture-6-1-03.txt")); os.symlink(outside, os.path.join(folder, "holds-6-1-T2-4x4-115.raw"))
        for name in ("picture-6-1-02.txt", "picture-6-1-03.txt", "holds-6-1-T2-4x4-115.raw"): os.utime(os.path.join(folder, name), (time.time() - 8 * 24 * HOUR,) * 2, follow_symlinks=False)
    elif what == "is":
        folder, outside, how, log = sys.argv[2:]; there, wrong = state(folder), []
        ours = [f"picture-7-1-{k:02}.txt" for k in range(OURS)]; new = [n for n in there if re.fullmatch(r"picture-\d+-[12]-\d+\.txt", n) and not n.startswith(("picture-6-", "picture-7-"))]
        if state(outside).keys() != {"precious", "picture-6-1-09.txt"} or any(s[1] != 1000 for s in state(outside).values()): wrong.append("what lies outside was touched")
        if how != "link":
            for name in STAY + ["picture-6-1-02.txt", "picture-6-1-03.txt", "holds-6-1-T2-4x4-115.raw"]:
                if name not in there: wrong.append(f"{name} is gone, and it is not ours")
            for name in OLD:
                if name in there: wrong.append(f"{name} is older than a week, and there")
            if not os.path.islink(os.path.join(folder, "picture-6-1-03.txt")): wrong.append("a link is another thing now")
        left = [n for n in ours if n in there]
        # (400 MB of ours, and 300 may be there: down to 225 or less, so that four of 50 stay)
        if how in ("room", "none", "old") and left != (ours[4:] if how == "room" else ours): wrong.append(f"of our own files {left} are there")
        text = open(log, errors="replace").read(); lines = [m[1] for m in re.finditer(r"v3dpicture \d+\.\d+ (JOBS: .*)", text)]
        ends = len(re.findall(r"v3dpicture \d+\.\d+ END", text))
        if ends != 2: wrong.append(f"two pictures were to be told, and {ends} came to their end: the program did not wait for the others, or nothing told them")
        if how == "room" and not (new and all(re.match(r"JOBS: \d+ files with ", l) for l in lines) and sum(int(l.split()[1]) for l in lines) == len(new)): wrong.append(f"{len(new)} files, and the lines say {lines}")
        if how in ("none", "link") and (new or not lines or any(not re.match(r"JOBS: 0 files written, and NONE from P\d+ on: .+", l) for l in lines)): wrong.append(f"{len(new)} files, and the lines say {lines}")
        if how == "old" and (new or lines): wrong.append(f"nobody asked for files, and there are {len(new)}")
        for w in wrong: print("toldjobs: WRONG:", w)
        print(f"{len(new)} new files, {len(left)} of {OURS} of ours, {len(there)} things there" + (f"; {lines[0][:170]}" if lines else ""))
        sys.exit(bool(wrong))
    else: sys.exit(__doc__)


if __name__ == "__main__":
    main()
