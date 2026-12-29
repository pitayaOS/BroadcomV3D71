#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""visit-linux.py <folder> [<scene>...]: on a Raspberry Pi 5 under Linux, the jobs that tools/visit/make.sh made, one after the other, and each result against the right one.

<folder> has plan.txt, jobs/<scene>/job-*.txt.gz, compare.py and gpu-linux.py. Python 3 and nothing else; no root, nothing installed, no setting changed. All that it writes is in <folder>/results, which
must not be there yet. It stops for good at the first job that takes 0.4 s or fails, and begins none after plan.txt's seconds. Nothing here starts it again.

The folder comes to a Pi by hand: nothing in tools/visit reaches a Pi by itself.

    --pretend <build/visit/job>    on a Mac, without a GPU: the jobs run on the V3D in software, in memory of a file. The copy unit is left out.

plan.txt: "seconds <n>", "bytes <hexadecimal>", "gpu 7.1.<n>", "from <hexadecimal>" (where the jobs' memory begins), then a line for each scene: <scene> <how often> <what it decides>.
A job's file is as tools/gpu-linux.py reads them: "span", "@address bytes" what is in memory before the job; and "right address bytes": what is there after it and was not before; "own address
bytes": what the GPU uses as it likes, or what the plug-in says that nobody reads after the job (meaning.py); "picture" and "numbers": what is in the memory that the job writes. So every byte
of each page that the job reads or writes is compared, also those that it should have left alone, and each as what it is: compare.py. again.py judges results that are there already."""
import ctypes
import glob
import gzip
import importlib.util
import os
import subprocess
import sys
import tempfile
import time
import mmap

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)
import compare

R8, RG8 = 0, 2  # the copy unit's names for pixels are those of textures


class Stop(Exception):
    """Nothing more may run"""


def module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


class Tfu(ctypes.Structure):  # struct drm_v3d_submit_tfu of Linux's v3d_drm.h (MIT)
    _fields_ = [(n, ctypes.c_uint32) for n in ("icfg", "iia", "iis", "ica", "iua", "ioa", "ios")] + [("coef", ctypes.c_uint32 * 4), ("bo_handles", ctypes.c_uint32 * 4),
                ("in_sync", ctypes.c_uint32), ("out_sync", ctypes.c_uint32), ("flags", ctypes.c_uint32), ("extensions", ctypes.c_uint64), ("ioc", ctypes.c_uint32), ("pad", ctypes.c_uint32)]


class Gpu:
    def __init__(self, g, size):
        self.g, self.fd = g, g.open_v3d()
        self.revision = "7.1.%d" % g.patch(self.fd)
        self.handle, self.base, self.memory = g.buffer(self.fd, size)

    def submit(self, request, what):
        g, began, failed = self.g, time.monotonic(), None
        try:
            g.fcntl.ioctl(self.fd, request, what)
            g.fcntl.ioctl(self.fd, g.DRM_IOCTL_V3D_WAIT_BO, g.WaitBo(handle=self.handle, timeout_ns=3_000_000_000))
        except OSError as why:
            failed = why
        took = time.monotonic() - began
        if failed is not None or took * 1e6 >= g.SLOW:
            raise Stop("STOPPED: %s after %.0f ms: the GPU may have hung" % (failed or "a job", took * 1000))
        return took

    def run(self, path, job):
        g, handles = self.g, (ctypes.c_uint32 * 1)(self.handle)
        if job["compute"]:
            what = g.SubmitCsd(bo_handles=ctypes.addressof(handles), bo_handle_count=1)
            for k in range(7):
                what.cfg[k] = job["compute"][k]
            return self.submit(g.DRM_IOCTL_V3D_SUBMIT_CSD, what)
        a, b, c, d = job["lists"]
        what = g.SubmitCl(bcl_start=a, bcl_end=b, rcl_start=c, rcl_end=d, bo_handles=ctypes.addressof(handles), bo_handle_count=1, flags=g.DRM_V3D_SUBMIT_CL_FLUSH_CACHE)
        what.qts, what.qma, what.qms = job["tiles"]
        return self.submit(g.DRM_IOCTL_V3D_SUBMIT_CL, what)

    def copy_unit(self, tfu):
        tfu.bo_handles[0] = self.handle
        return self.submit(self.g.iow(self.g.DRM_COMMAND_BASE + 0x06, ctypes.sizeof(Tfu)), tfu)


class Pretended:
    """tools/visit/job.c"""

    def __init__(self, g, size, tool, revision):
        self.tool, self.revision, self.base = tool, revision, 0
        self.file = tempfile.NamedTemporaryFile(prefix="visit-", suffix=".memory")
        self.file.truncate((size + 0x3fff) & ~0x3fff)
        self.memory = mmap.mmap(self.file.fileno(), 0)

    def run(self, path, job):
        text = tempfile.NamedTemporaryFile("w", suffix=".txt")
        text.write(gzip.open(path, "rt").read())
        text.flush()
        said = subprocess.run([self.tool, self.file.name, text.name], capture_output=True, text=True)
        if said.returncode:
            raise Stop("STOPPED: %s: %s" % (path, (said.stderr or "ended with %d" % said.returncode).strip()[:300]))
        return 0.001


class Visit:
    def __init__(self, folder, pretend):
        self.folder, self.out = folder, os.path.join(folder, "results")
        lines = [line.rstrip("\n") for line in open(os.path.join(folder, "plan.txt")) if line.strip()]
        about = dict(line.split(None, 1) for line in lines[:4])
        self.scenes = [line.split(None, 2) for line in lines[4:]]
        self.end, size = time.monotonic() + float(about["seconds"]), int(about["bytes"], 16)
        os.mkdir(self.out)
        self.log = open(os.path.join(self.out, "said.txt"), "w")
        self.g = module("gpu_linux", os.path.join(HERE if pretend is None else os.path.dirname(HERE), "gpu-linux.py"))
        self.gpu = Pretended(self.g, size, pretend, about["gpu"]) if pretend else Gpu(self.g, size)
        self.pretends, self.size = pretend is not None, size
        if self.gpu.revision != about["gpu"]:
            raise Stop("not run: the jobs are for V3D %s, and this is V3D %s: V3DPATCH=%s tools/visit/make.sh" % (about["gpu"], self.gpu.revision, self.gpu.revision.split(".")[-1]))
        if self.gpu.base > int(about["from"], 16):
            raise Stop("not run: Linux has the buffer at 0x%x, behind the jobs' memory: V3DSOFTBASE=%x tools/visit/make.sh" % (self.gpu.base, self.gpu.base + 0x3ffffff & ~0x3ffffff))
        self.say("V3D %s, 0x%x bytes at 0x%x" % (self.gpu.revision, size, self.gpu.base))

    def say(self, text):
        print(text, flush=True)
        self.log.write(text + "\n")
        self.log.flush()

    def put(self, address, data):
        at = address - self.gpu.base
        if at < 0 or at + len(data) > self.size:
            raise Stop("not run: memory at 0x%x is not in the buffer" % address)
        self.gpu.memory[at:at + len(data)] = data

    def got(self, address, size):
        return bytes(self.gpu.memory[address - self.gpu.base:address - self.gpu.base + size])

    def one(self, scene, path, times):
        """A job, run so many times: the least time, and what is not as it should be"""
        with gzip.open(path, "rt") as f:
            lines = f.read().splitlines()
        with tempfile.NamedTemporaryFile("w", suffix=".txt") as plain:  # (read_job() takes a file, and leaves out lines that it does not know)
            plain.write("\n".join(line for line in lines if not line.startswith("right ")))
            plain.flush()
            job = self.g.read_job(plain.name)
        right = [(int(w[1], 16), bytes.fromhex(w[2])) for w in (line.split() for line in lines) if w and w[0] == "right"]
        own = [(int(w[1], 16), int(w[2], 16)) for w in (line.split() for line in lines) if w and w[0] == "own"]
        least = None
        for _ in range(times):
            if time.monotonic() > self.end:
                raise Stop("STOPPED: the time for the whole visit is over")
            for address, size in job["spans"]:
                self.put(address, bytes(size))
            for address, size in own:
                self.put(address, bytes(size))
            for address, data in job["pieces"]:
                self.put(address, data)
            took = self.gpu.run(path, job)
            least = took if least is None else min(least, took)
        # what the pages should be: as they were, and what the job makes; and what each number that is another means (compare.py)
        kept, apart = [], compare.Apart(compare.Notes(lines), self.right_at(job["pieces"] + right))
        for address, size in job["spans"]:
            for at, data in compare.differences(apart.notes, address, apart.right_at(address, size), self.got(address, size), apart):
                kept.append("got %x %s\n" % (at, data.hex()))
        if kept:
            with gzip.open(os.path.join(self.out, "%s-%s" % (scene, os.path.basename(path))), "wt") as f:
                f.writelines(kept)
        return least, apart

    @staticmethod
    def right_at(pieces):
        """What makes the right bytes of a stretch of memory"""
        def at(address, size):
            page = bytearray(size)
            for begin, data in pieces:
                a, b = max(begin, address), min(begin + len(data), address + size)
                if a < b:
                    page[a - address:b - address] = data[a - begin:b - begin]
            return bytes(page)
        return at

    def scene(self, name, times, decides):
        paths = sorted(glob.glob(os.path.join(self.folder, "jobs", name, "job-*.txt.gz")))
        if not paths:
            raise Stop("not run: no jobs of %s" % name)
        alike, nearly, bad, took = 0, 0, [], []
        for path in paths:
            least, apart = self.one(name, path, times)
            took.append(least)
            how = apart.verdict()
            alike += how == "RIGHT"
            nearly += how == "NEARLY"
            if how != "RIGHT":
                bad.append("   %s: %s: %s" % (os.path.basename(path)[:-7], how, "; ".join(apart.says())))
        verdict = "RIGHT" if alike == len(paths) else "NEARLY RIGHT" if alike + nearly == len(paths) else "WRONG"
        self.say("%s: %s: %d of %d jobs give the right bytes%s%s. Decides: %s" % (
            name, verdict, alike, len(paths), ", %d but for rounding" % nearly if nearly else "", "; the least times: " + ", ".join("%.3f ms" % (t * 1000) for t in took) if times > 1 else "", decides))
        for line in bad[:20]:
            self.say(line)
        return verdict

    def strips(self):
        """The copy unit and the video decoder's strips of 8 bits, 128 bytes wide: which way to say a strip's height is right, and the time of a large picture.
        Only ways that stay in the buffer if the unit takes the number for lines or for blocks: one that reads elsewhere is a fault of the GPU's memory unit, and may hang it"""
        base = self.gpu.base
        into = self.size * 2 // 3 & ~0xffff

        def picture(width, height, tall, kind):
            each = 2 if kind == RG8 else 1
            data = bytearray((width * each + 127) // 128 * 128 * tall)
            rows = [bytes((x * 7 + y * 13 + x // 64) & 255 for x in range(width * each)) for y in range(min(height, 256))]
            for y in range(height):
                for s in range((width * each + 127) // 128):
                    part = rows[y % 256][s * 128:(s + 1) * 128]
                    at = s * tall * 128 + y * 128
                    data[at:at + len(part)] = part
            return bytes(data), rows, each

        ways = {"lines of a strip": lambda tall: tall, "lines less one": lambda tall: tall - 1, "blocks of 8 lines": lambda tall: tall // 8,
                "bytes of a strip by 256": lambda tall: tall * 128 // 256}
        good = None
        for kind, name in ((R8, "luma"), (RG8, "chroma")):
            data, rows, each = picture(400, 100, 112, kind)
            for way, says in ways.items():
                self.put(base, data)
                self.put(base + into, b"\xa5" * (512 * each * 101))
                tfu = Tfu(icfg=kind << 16 | 1 << 23, iia=base, iis=says(112), ioa=base + into, ios=100 << 16 | 400, ioc=512 << 16)
                took = self.gpu.copy_unit(tfu)
                out = self.got(base + into, 512 * each * 100)
                same = sum(out[y * 512 * each:y * 512 * each + 400 * each] == rows[y] for y in range(100))
                left = sum(out[y * 512 * each:y * 512 * each + 400 * each].count(0xa5) for y in range(100))
                self.say("copy unit, strips, %s, said as %s: %d of 100 lines right, %.3f ms; %d of %d bytes as they were before" % (name, way, same, took * 1000, left, 100 * 400 * each))
                if same != 100:  # (what it made instead says how it read them: nobody can ask the Pi again)
                    with gzip.open(os.path.join(self.out, "strips-%s-%s.gz" % (name, way.replace(" ", "-"))), "wb") as f:
                        f.write(out)
                if same == 100 and good is None:
                    good = way
        self.say("copy unit, strips: %s. Decides: whether films of 8 bits need no program" % ("RIGHT, a strip's height is said as " + good if good else "none of these ways is right"))
        if good is None:
            return
        for kind, width, height, name in ((R8, 3840, 2160, "luma"), (RG8, 1920, 1080, "chroma")):
            data, rows, each = picture(width, height, height, kind)
            self.put(base, data)
            took = [self.gpu.copy_unit(Tfu(icfg=kind << 16 | 1 << 23, iia=base, iis=ways[good](height), ioa=base + into, ios=height << 16 | width, ioc=width << 16)) for _ in range(5)]
            self.say("copy unit, strips, %s of 3840 x 2160: %.3f ms at least, of 5" % (name, min(took) * 1000))


def health():
    said = []
    for what in (["measure_clock", "v3d"], ["measure_temp"], ["get_throttled"]):
        try:
            said.append(subprocess.run(["vcgencmd", *what], capture_output=True, text=True, timeout=5).stdout.strip() or "%s: nothing" % what[0])
        except (OSError, subprocess.SubprocessError):
            said.append("%s: not known" % what[0])
    return ", ".join(said)


def main():
    rest = sys.argv[1:]
    pretend = None
    if "--pretend" in rest:
        at = rest.index("--pretend")
        pretend = os.path.abspath(rest[at + 1])
        del rest[at:at + 2]
    if not rest:
        sys.exit(__doc__)
    visit, count = None, {"RIGHT": 0, "NEARLY RIGHT": 0, "WRONG": 0}
    try:
        visit = Visit(os.path.abspath(rest[0]), pretend)
        visit.say("before: " + ("no GPU" if pretend else health()))
        for name, times, decides in visit.scenes:
            if len(rest) > 1 and name not in rest[1:]:
                continue
            if name != "copy-unit":
                count[visit.scene(name, int(times) if pretend is None else 1, decides)] += 1
            elif not visit.pretends:
                visit.strips()
        visit.say("after: " + ("no GPU" if pretend else health()))
        visit.say("visit: of %d scenes " % sum(count.values()) + ", ".join("%d %s" % (n, what) for what, n in count.items()))
    except Stop as why:
        (visit.say if visit else print)(str(why))
        return 3
    return 0 if count["WRONG"] == 0 and (pretend is None or count["NEARLY RIGHT"] == 0) else 1


if __name__ == "__main__":
    sys.exit(main())
