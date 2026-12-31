#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""loads.py: which tiles a pass loads, by its job file (V3DLISTS), which has the lists that the GPU is given.

    tools/loads.py <job.txt>...                         a line for each job, and the sum of them
    tools/loads.py --desk <folder>                      the same of tools/desk.m's folder, a line for each scene's first picture and one for the others
    tools/loads.py --check <folder> <what was said>     the job files of tools/loads.m, whose cases say what has to be loaded, against that

A group of tiles is counted once for each attachment that is loaded into it. Of a pass whose list the kext shortens ("skips") the groups count that it may draw at most: a scene of
Core Animation that changes little loads fewer of these. The bytes are for pictures of four bytes a pixel.
"""
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import lists

TABLE = lists.commands()


def commands(memory, at, end):
    for _ in range(1 << 20):
        first = memory.read(at, 1) if at != end else None
        if first is None or first[0] not in TABLE:
            return
        length, names = TABLE[first[0]]
        data = memory.read(at, length)
        yield names.get(None) or names.get(data[1] & 15), data
        at += length


class Job:
    """`groups`: for each group of tiles that is drawn, the attachments that are loaded into it (8 is depth or stencil), in the order of the list"""

    def __init__(self, path):
        text = open(path).read().split("\n")
        first = [int(word, 16) for word in text[0].split()]
        memory = lists.Memory([(int(line.split()[0][1:], 16), bytes.fromhex("".join(line.split()[1:]))) for line in text if line.startswith("@")])
        self.groups, self.size, self.twice, loads = {}, (0, 0), False, ()
        self.looks = any(line.startswith("skips ") for line in text)  # the kext is asked for tiles with nothing in them
        self.tiles, self.group, self.width, self.height = (1, 1), (1, 1), 0, 0
        for name, data in commands(memory, first[2], first[3]):
            if name == "TILE_RENDERING_MODE_CFG_COMMON":
                self.width, self.height = (int.from_bytes(data[n:n + 2], "little") for n in (2, 4))
            elif name == "MULTICORE_RENDERING_SUPERTILE_CFG":
                # both less one; the frame's in tiles is 12 bits each
                self.group = (data[1] + 1, data[2] + 1)
                frame = int.from_bytes(data[5:8], "little")
                self.tiles = (frame & 4095, frame >> 12)
            elif name == "START_ADDRESS_OF_GENERIC_TILE_LIST":
                start, end = (int.from_bytes(data[n:n + 4], "little") for n in (1, 5))
                loads = tuple(d[1] & 15 for n, d in commands(memory, start, end) if n == "LOAD_TILE_BUFFER_GENERAL")
            elif name == "SUPERTILE_COORDINATES":
                self.twice |= (data[1], data[2]) in self.groups
                self.groups[data[1], data[2]] = loads
        self.loads = sum(len(l) for l in self.groups.values())

    def pixels(self, attachment=None):
        """Of the picture, that are loaded for an attachment, or for all of them together"""
        sum_ = 0
        across, down = (max(1, n) for n in self.tiles)
        tile = [8 << k for k in range(4)]
        wide, high = (next((t for t in tile if -(-side // t) == n), 64) for side, n in ((self.width, across), (self.height, down)))
        for (x, y), loads in self.groups.items():
            w = min((x + 1) * self.group[0] * wide, self.width) - x * self.group[0] * wide
            h = min((y + 1) * self.group[1] * high, self.height) - y * self.group[1] * high
            sum_ += max(w, 0) * max(h, 0) * (len(loads) if attachment is None else loads.count(attachment))
        return sum_


def line(name, jobs):
    loading = [j for j in jobs if j.loads]
    print(f"{name:24} {len(jobs):3} passes, {len(loading):3} of them load; {sum(j.loads for j in jobs):6} groups of tiles loaded of {sum(len(j.groups) for j in jobs):6}, "
          f"{4 * sum(j.pixels() for j in jobs) / 1e6:8.2f} MB")


def desk(folder):
    all_ = []
    scenes = {}
    for row in open(folder + "/desk.txt"):
        name, number, first, end = row.split()[:4]
        jobs = [Job(f"{folder}/job-{n:03d}.txt") for n in range(int(first), int(end))]
        scenes.setdefault(name + (", first" if number == "0" else ", then"), []).extend(jobs)
        all_ += jobs
    for name, jobs in scenes.items():
        line(name, jobs)
    line("all", all_)


def check(folder, said):
    """What each case has to load: the last word of its line in `tools/loads.m --list`"""
    wanted = dict(row.split() for row in open(said))
    wrong = seen = asked = 0
    for row in open(folder + "/said.txt"):
        words = row.split()
        if len(words) != 5 or words[0] != "case":
            continue
        name, first, end = words[1], int(words[2]), int(words[3])
        seen += 1
        jobs = [Job(f"{folder}/job-{n:03d}.txt") for n in range(first, end)]
        jobs = [j for j in jobs if j.groups]
        if not jobs:
            print(f"{name}: no pass")
            continue
        job, says, bad = jobs[-1], [], jobs[-1].twice
        for want in wanted.get(name, "").split(","):
            want, _, which = want.partition("-")
            loaded = [[i for i in l if which == "" or i == int(which)] for l in job.groups.values()]
            got = "no" if not any(loaded) else "all" if all(loaded) else "some"
            says.append(f"loads {got}{' of attachment ' + which if which else ''}: {sum(map(bool, loaded))} of {len(loaded)} groups of tiles{', and should ' + want if want and got != want else ''}")
            bad |= bool(want) and got != want
            # all pixels are drawn: none of its tiles is empty, and which groups are drawn has to be known without the kext
            if want == "no" and which == "" and (job.looks or words[4] != "knows"):
                bad = True
                says.append("the kext looks for empty tiles, of which there are none" if job.looks else "nobody knows which groups were drawn")
        asked += job.looks
        wrong += bad
        print(f"{name}: {'FAILED: ' if bad else ''}{'; '.join(says)}{', and draws some twice' if job.twice else ''}")
    print(f"loads: {seen - wrong} of {seen} load what they have to; of {asked} the kext is asked for empty tiles{'' if asked else ': FAILED: of none'}")
    wrong += not asked
    return wrong


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    if sys.argv[1] == "--desk":
        desk(sys.argv[2])
    elif sys.argv[1] == "--check":
        sys.exit(check(sys.argv[2], sys.argv[3]) != 0)
    else:
        every = [Job(path) for path in sys.argv[1:]]
        for path, job in zip(sys.argv[1:], every):
            line(path.rsplit("/", 1)[-1], [job])
        line("all", every)
