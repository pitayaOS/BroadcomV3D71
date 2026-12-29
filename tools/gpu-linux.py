#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""gpu-linux.py: runs the jobs that the plug-in writes (V3DLISTS) on a Raspberry Pi 5's GPU under Linux, through Linux's own
interface to it, /dev/dri, and gives back what the jobs stored. No macOS boot: a job takes milliseconds.

On the Pi (Python 3, nothing else):
    gpu-linux.py patch                     the GPU's revision, 7.1.<patch>, for V3DPATCH
    gpu-linux.py base <bytes>              one buffer of that size: prints the GPU's address of it, which the plug-in is to
                                           count its memory from (V3DBASE). Linux gives the same address again to the same
                                           request while nothing else uses the GPU.
    gpu-linux.py run <bytes> <job.txt>...  each job: its memory into the buffer at its addresses, the job run, then every picture
                                           it stored ("stored ..." lines) into <job>.<name>.raw beside it. Prints one line a job.

From the Mac, tools/linux-gpu.sh does the copying. The structures and numbers are those of Linux's include/uapi/drm/v3d_drm.h
and drm.h, which are under the MIT licence: the interface, not Linux's code.
"""
import ctypes
import fcntl
import mmap
import os
import struct
import sys
import time

DRM_COMMAND_BASE = 0x40


def iowr(nr, size):
    return (3 << 30) | (size << 16) | (ord('d') << 8) | nr


def iow(nr, size):
    return (1 << 30) | (size << 16) | (ord('d') << 8) | nr


class Version(ctypes.Structure):
    _fields_ = [("major", ctypes.c_int), ("minor", ctypes.c_int), ("patch", ctypes.c_int), ("name_len", ctypes.c_size_t),
                ("name", ctypes.c_char_p), ("date_len", ctypes.c_size_t), ("date", ctypes.c_char_p),
                ("desc_len", ctypes.c_size_t), ("desc", ctypes.c_char_p)]


class CreateBo(ctypes.Structure):
    _fields_ = [("size", ctypes.c_uint32), ("flags", ctypes.c_uint32), ("handle", ctypes.c_uint32), ("offset", ctypes.c_uint32)]


class MmapBo(ctypes.Structure):
    _fields_ = [("handle", ctypes.c_uint32), ("flags", ctypes.c_uint32), ("offset", ctypes.c_uint64)]


class WaitBo(ctypes.Structure):
    _fields_ = [("handle", ctypes.c_uint32), ("pad", ctypes.c_uint32), ("timeout_ns", ctypes.c_uint64)]


class GetParam(ctypes.Structure):
    _fields_ = [("param", ctypes.c_uint32), ("pad", ctypes.c_uint32), ("value", ctypes.c_uint64)]


class SubmitCl(ctypes.Structure):
    _fields_ = [("bcl_start", ctypes.c_uint32), ("bcl_end", ctypes.c_uint32), ("rcl_start", ctypes.c_uint32), ("rcl_end", ctypes.c_uint32),
                ("in_sync_bcl", ctypes.c_uint32), ("in_sync_rcl", ctypes.c_uint32), ("out_sync", ctypes.c_uint32),
                ("qma", ctypes.c_uint32), ("qms", ctypes.c_uint32), ("qts", ctypes.c_uint32), ("bo_handles", ctypes.c_uint64),
                ("bo_handle_count", ctypes.c_uint32), ("flags", ctypes.c_uint32), ("perfmon_id", ctypes.c_uint32), ("pad", ctypes.c_uint32),
                ("extensions", ctypes.c_uint64)]


class SubmitCsd(ctypes.Structure):
    _fields_ = [("cfg", ctypes.c_uint32 * 7), ("coef", ctypes.c_uint32 * 4), ("bo_handles", ctypes.c_uint64), ("bo_handle_count", ctypes.c_uint32),
                ("in_sync", ctypes.c_uint32), ("out_sync", ctypes.c_uint32), ("perfmon_id", ctypes.c_uint32), ("extensions", ctypes.c_uint64),
                ("flags", ctypes.c_uint32), ("pad", ctypes.c_uint32)]


DRM_IOCTL_VERSION = iowr(0x00, ctypes.sizeof(Version))
DRM_IOCTL_V3D_SUBMIT_CL = iowr(DRM_COMMAND_BASE + 0x00, ctypes.sizeof(SubmitCl))
DRM_IOCTL_V3D_WAIT_BO = iowr(DRM_COMMAND_BASE + 0x01, ctypes.sizeof(WaitBo))
DRM_IOCTL_V3D_CREATE_BO = iowr(DRM_COMMAND_BASE + 0x02, ctypes.sizeof(CreateBo))
DRM_IOCTL_V3D_MMAP_BO = iowr(DRM_COMMAND_BASE + 0x03, ctypes.sizeof(MmapBo))
DRM_IOCTL_V3D_GET_PARAM = iowr(DRM_COMMAND_BASE + 0x04, ctypes.sizeof(GetParam))
DRM_IOCTL_V3D_SUBMIT_CSD = iow(DRM_COMMAND_BASE + 0x07, ctypes.sizeof(SubmitCsd))
V3D_PARAM_V3D_HUB_IDENT3 = 3
DRM_V3D_SUBMIT_CL_FLUSH_CACHE = 0x01


def open_v3d():
    """The card whose driver is v3d: the GPU, not the display"""
    for name in sorted(os.listdir("/dev/dri")):
        if not name.startswith("card") and not name.startswith("renderD"):
            continue
        fd = os.open("/dev/dri/" + name, os.O_RDWR)
        buf = ctypes.create_string_buffer(64)
        v = Version(name_len=64, name=ctypes.cast(buf, ctypes.c_char_p))
        try:
            fcntl.ioctl(fd, DRM_IOCTL_VERSION, v)
            if buf.value == b"v3d":
                return fd
        except OSError:
            pass
        os.close(fd)
    sys.exit("gpu-linux: no v3d device in /dev/dri")


def buffer(fd, size):
    bo = CreateBo(size=size)
    fcntl.ioctl(fd, DRM_IOCTL_V3D_CREATE_BO, bo)
    m = MmapBo(handle=bo.handle)
    fcntl.ioctl(fd, DRM_IOCTL_V3D_MMAP_BO, m)
    memory = mmap.mmap(fd, size, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=m.offset)
    return bo.handle, bo.offset, memory


def read_job(path):
    lines = [line for line in open(path).read().splitlines() if not line.startswith("#")]
    first = [int(w, 16) for w in lines[0].split()]
    job = {"lists": first, "pieces": [], "spans": [], "stored": [], "tiles": None, "skips": None, "compute": None, "sampled": [], "fresh": False}
    for line in lines[1:]:
        words = line.split()
        if not words:
            continue
        if words[0].startswith("@"):
            job["pieces"].append((int(words[0][1:], 16), bytes.fromhex(words[1]) if len(words) > 1 else b""))
        elif words[0] == "span":
            job["spans"].append((int(words[1], 16), int(words[2], 16)))
        elif words[0] == "surface":
            SURFACES.setdefault(int(words[1], 16), set()).add((int(words[2], 16), int(words[3], 16)))
        elif words[0] == "sampled" and len(words) >= 9:
            job["sampled"].append([int(w, 16) for w in words[1:9]])
        elif words[0] == "compute":
            job["compute"] = [int(w, 16) for w in words[1:8]]
        elif words[0] == "tiles":
            job["tiles"] = [int(w, 16) for w in words[1:4]]
        elif words[0] == "skips":
            job["skips"] = [int(w, 16) for w in words[1:11]]
        elif words[0] == "fresh":  # this job begins something that has nothing to do with the jobs before (tools/functions.sh: another kernel)
            job["fresh"] = True
        elif words[0] == "stored":
            job["stored"].append((words[1], *(int(w, 16) for w in words[2:7])))
    return job


def utile_size(cpp):
    return (8 if cpp <= 2 else 4 if cpp <= 8 else 2), (8 if cpp == 1 else 4 if cpp <= 4 else 2)


def places(width, height, cpp, layout, padded):
    """Where each pixel of a picture is in the GPU's order for sampling, as the plug-in's BroadcomV3D71Tiling.m does it (Mesa's
    v3d_tiling.c): x, y and the offset in bytes"""
    uw, uh = utile_size(cpp)
    for y in range(height):
        for x in range(width):
            ux, uy = x // uw, y // uh
            if layout == 0:
                yield x, y, y * width * cpp + x * cpp
                continue
            if layout == 1:
                utile = 64 * (ux + uy)
            elif layout in (2, 3):
                columns = 1 if layout == 2 else 2
                utile = 256 * ((uy // 2) * columns + ux // 2) + (ux & 1) * 64 + (uy & 1) * 128
            else:
                bx, by = ux // 2, uy // 2
                if layout == 5 and (bx // 4) & 1:
                    by ^= 0x10
                blocks_high = padded // (2 * uh)
                utile = 256 * ((bx // 4) * blocks_high * 4 + bx % 4 + by * 4) + (uy & 1) * 128 + (ux & 1) * 64
            yield x, y, utile + (y % uh) * uw * cpp + (x % uw) * cpp


def tile(memory, base, source, row, width, height, cpp, to, layout, padded):
    """A picture's lines into the GPU's order for sampling"""
    lines = bytes(memory[source - base:source - base + row * height])
    for x, y, at in places(width, height, cpp, layout, padded):
        memory[to - base + at:to - base + at + cpp] = lines[y * row + x * cpp:y * row + x * cpp + cpp]


def unlike(stored, memory, base, width, height, cpp, to, layout, padded):
    """Of a copy that the GPU stored: the pixels that are not as in the one made just now from the picture itself"""
    differ = [(x, y) for x, y, at in places(width, height, cpp, layout, padded)
              if at + cpp <= len(stored) and stored[at:at + cpp] != bytes(memory[to - base + at:to - base + at + cpp])]
    if not differ:
        return "; the GPU's own copy at 0x%x is right" % to
    # A pass that ends within a block of 8 x 8 stores the whole block into the copy, and only its own pixels into the picture
    # (seen on V3D 7.1.10): what the plug-in makes anew after such a pass is the strips at its edges.
    right, bottom = min([x for x, y in differ if y == 0], default=width), min([y for x, y in differ if x == 0], default=height)
    inside = sum(x < right and y < bottom for x, y in differ)
    return "; the GPU's own copy at 0x%x: %d of %d pixels differ, %d of them within %d x %d, none beyond %d x %d" % (
        to, len(differ), width * height, inside, right, bottom, max(x for x, _ in differ) + 1, max(y for _, y in differ) + 1)


def stored_bytes(row, height, rows):
    """The bytes of a stored picture that a later job may load or sample. One in blocks, `rows` of them down, has them all in the place of
    a line's"""
    return row * height if rows == 0 else row


def draw_again(fd, handle, base, memory, job, before):
    """What the kext does between the two halves of a job with "skips" (BroadcomV3D71/V3DTiles.cpp): the renderer's list names only the
    groups of tiles that have something in them. Linux runs the halves in one go; so the memory is put back as it was before the job,
    but for the tiles' lists, and the renderer runs again by itself with the short list. What is stored is from this second time."""
    across, down, each, group_width, group_height, left, top, right, bottom, coordinates = job["skips"]
    _, lists, lists_bytes = job["tiles"]
    if bytes(memory[lists - base + lists_bytes - GUARD:lists - base + lists_bytes]) != b"\xa5" * GUARD:
        return "the binner used all of its memory and may have got more, which is gone: not drawn again"
    sorted_lists = bytes(memory[lists - base:lists - base + lists_bytes])
    for address, data in before:
        memory[address - base:address - base + len(data)] = data
    memory[lists - base:lists - base + lists_bytes] = sorted_lists
    commands, groups = b"", 0
    for row in range(top, bottom):
        for column in range(left, right):
            tiles = [y * across + x for y in range(row * group_height, min(down, (row + 1) * group_height))
                     for x in range(column * group_width, min(across, (column + 1) * group_width))]
            if any(sorted_lists[t * each] != 18 for t in tiles):
                commands += bytes((23, column, row))
                groups += 1
    said = "%d of %d groups of tiles" % (groups, (right - left) * (bottom - top))
    if groups == 0:
        return said + ": nothing to draw"
    commands += b"\x0d"
    memory[coordinates - base:coordinates - base + len(commands)] = commands
    handles = (ctypes.c_uint32 * 1)(handle)
    submit = SubmitCl(rcl_start=job["lists"][2], rcl_end=coordinates + len(commands), bo_handles=ctypes.addressof(handles), bo_handle_count=1,
                      flags=DRM_V3D_SUBMIT_CL_FLUSH_CACHE)
    began = time.monotonic()
    fcntl.ioctl(fd, DRM_IOCTL_V3D_SUBMIT_CL, submit)
    fcntl.ioctl(fd, DRM_IOCTL_V3D_WAIT_BO, WaitBo(handle=handle, timeout_ns=3_000_000_000))
    took = (time.monotonic() - began) * 1e6
    TOOK[0] = max(TOOK[0], took)
    return "%s in %.0f us" % (said, took)


GUARD = 16384  # bytes at the end of the memory for the tiles' lists that a job should not reach
SURFACES = {}  # IOSurface id: {(address, bytes)}, the ranges of the textures over it, which are one memory on a Mac
COPIES = {}  # address: bytes of a copy for sampling that this run made from what a job drew; on the Pi's own memory it stays
OWN = {}  # address: bytes of a copy for sampling that a pass stored into, until the next copy made there is compared with them
MAC = {}  # address: the Mac's bytes there when the job that drew there ran: still those, and nothing wrote there since
SLOW = 400_000  # microseconds: no job of ours takes so long unless it hangs, and Linux then resets the GPU
TOOK = [0.0]  # the longest that a job of this run took
DRAWN = {}  # address: bytes that earlier jobs of this run stored there; a copy for sampling that a later job made anew takes them


def run(fd, handle, base, memory, size, path):
    job = read_job(path)
    if job["fresh"]:
        for kept in (DRAWN, MAC, COPIES, OWN):
            kept.clear()
    for address, length in job["spans"]:
        if address < base or address + length > base + size:
            return "the job's memory at 0x%x is not in the buffer at 0x%x: make it with V3DBASE=0x%x" % (address, base, base)
    # What a job stores has to be in the ranges that it names: only there is what the jobs before left kept. (Copies for sampling once
    # were not: a pass that drew only some tiles left zeros in the others, which no Mac and no driver does.)
    for name, address, row, _, height, rows in job["stored"]:
        length = stored_bytes(row, height, rows)
        if not any(start <= address and address + length <= start + count for start, count in job["spans"]):
            return "FAILED: it stores %s at 0x%x, which is in no range that it names" % (name, address)
    # the memory as the job left it: zeros where it has no bytes, as the kext's new memory has
    for address, length in job["spans"]:
        memory[address - base:address - base + length] = bytes(length)
    for address, data in job["pieces"]:
        memory[address - base:address - base + len(data)] = data
    # What jobs before drew or wrote, as they left it, the GPU's memory keeping it: a pass that loads its attachments, a draw
    # that samples what a kernel wrote. The job file has the Mac's bytes there, where no GPU drew; where those are what the Mac
    # had when the job that drew there ran, nothing has written there since.
    mac = {}
    for stored in job["stored"]:
        mac[stored[1]] = bytes(memory[stored[1] - base:stored[1] - base + stored_bytes(stored[2], stored[4], stored[5])])
        for ranges in SURFACES.values():  # and the other textures over the same IOSurface
            if any(start == stored[1] for start, _ in ranges):
                for start, length in ranges:
                    mac.setdefault(start, bytes(memory[start - base:start - base + length]))
    spans = job["spans"]
    counted = {stored[1] for stored in job["stored"] if stored[0].startswith("visibility")}  # the driver starts these at zero for each job
    for address, drawn in DRAWN.items():
        inside = address not in counted and any(start <= address and address + len(drawn) <= start + length for start, length in spans)
        if inside and MAC.get(address) == bytes(memory[address - base:address - base + len(drawn)]):
            memory[address - base:address - base + len(drawn)] = drawn
            if os.environ.get("GPULINUXDEBUG"):
                print("  kept 0x%x (%d bytes) as a job before left it" % (address, len(drawn)))
        elif inside and os.environ.get("GPULINUXDEBUG"):
            print("  0x%x: written since (%s)" % (address, "no Mac bytes kept" if address not in MAC else "the Mac's bytes differ"))
    # the copies for sampling that the plug-in made anew for this job: again, from what the jobs before drew. (The job file's
    # pieces are what the Mac had, where no GPU drew.)
    noted = {note[5] for note in job["sampled"]}
    compared = ""
    for source, row, width, height, cpp, to, layout, padded in job["sampled"]:
        drawn = DRAWN.get(source)
        if drawn is None:  # drawn through another texture over the same IOSurface, before this one was known
            for ranges in SURFACES.values():
                if any(start == source for start, _ in ranges):
                    drawn = next((DRAWN[start] for start, _ in ranges if start in DRAWN), None)
        length = row * height if layout == 0 else padded * ((width + 15) // 16 * 16) * cpp
        # what earlier copies had in this memory is gone, wherever in it they began (but not the levels beside it)
        for old in [old for old, data in COPIES.items() if old == to or (old not in noted and old < to + length and to < old + len(data))]:
            del COPIES[old]
        if drawn is not None:
            memory[source - base:source - base + len(drawn)] = drawn
            tile(memory, base, source, row, width, height, cpp, to, layout, padded)
            if to in OWN:
                compared += unlike(OWN.pop(to), memory, base, width, height, cpp, to, layout, padded)
            COPIES[to] = bytes(memory[to - base:to - base + length])
        # else made from what the program wrote: the job's own bytes are right
    # copies made from drawings by earlier jobs, which the plug-in had no need to make again: as they were made
    for to, data in COPIES.items():
        if to not in noted and any(address <= to < address + len(piece) for address, piece in job["pieces"]):
            memory[to - base:to - base + len(data)] = data
    handles = (ctypes.c_uint32 * 1)(handle)
    if job["compute"] is not None:
        submit = SubmitCsd(bo_handles=ctypes.addressof(handles), bo_handle_count=1)
        for k in range(7):
            submit.cfg[k] = job["compute"][k]
        request = DRM_IOCTL_V3D_SUBMIT_CSD
    else:
        bin_start, bin_end, render_start, render_end = job["lists"]
        state, lists, lists_bytes = job["tiles"]
        submit = SubmitCl(bcl_start=bin_start, bcl_end=bin_end, rcl_start=render_start, rcl_end=render_end, qma=lists, qms=lists_bytes,
                          qts=state, bo_handles=ctypes.addressof(handles), bo_handle_count=1, flags=DRM_V3D_SUBMIT_CL_FLUSH_CACHE)
        request = DRM_IOCTL_V3D_SUBMIT_CL
    before = []
    if job["skips"]:
        end = job["tiles"][1] + job["tiles"][2] - base
        memory[end - GUARD:end] = b"\xa5" * GUARD
        before = [(address, bytes(memory[address - base:address - base + length])) for address, length in job["spans"]]
    began = time.monotonic()
    again = ""
    try:
        fcntl.ioctl(fd, request, submit)
        fcntl.ioctl(fd, DRM_IOCTL_V3D_WAIT_BO, WaitBo(handle=handle, timeout_ns=3_000_000_000))
        took = (time.monotonic() - began) * 1e6
        TOOK[0] = max(TOOK[0], took)
        if job["skips"] and not os.environ.get("GPULINUXWHOLE"):
            again = "; then " + draw_again(fd, handle, base, memory, job, before)
    except OSError as error:
        TOOK[0] = max(TOOK[0], (time.monotonic() - began) * 1e6, SLOW) # the last one, however soon it failed
        return "FAILED: %s" % error
    names = []
    for name, address, row, width, height, rows in job["stored"]:
        if base <= address < base + size and stored_bytes(row, height, rows) != 0:
            length = stored_bytes(row, height, rows)
            DRAWN[address] = bytes(memory[address - base:address - base + length])
            if name.startswith("copy"):
                OWN[address] = DRAWN[address]
            MAC[address] = mac.get(address, b"")[:length]
            # a copy for sampling that this run made there is no longer what is there: a kernel wrote over it
            for to in [to for to, data in COPIES.items() if to < address + length and address < to + len(data)]:
                del COPIES[to]
            # and into the other textures over the same IOSurface
            for ranges in SURFACES.values():
                if any(start == address for start, _ in ranges):
                    for start, length in ranges:
                        if start != address:
                            data = DRAWN[address][:length]
                            memory[start - base:start - base + len(data)] = data
                            DRAWN[start] = data
                            MAC[start] = mac.get(start, b"")[:len(data)]
        if address < base or address >= base + size:
            continue
        if rows == 0:
            data = b"".join(memory[address - base + y * row:address - base + y * row + row] for y in range(height))
        else:
            data = memory[address - base:address - base + row]  # in blocks: as it is, for the Mac to read
        open("%s.%s.raw" % (path, name), "wb").write(data)
        names.append(name)
    return "done in %.0f us%s; stored %s%s" % (took, again, " ".join(names) or "nothing", compared)


def patch(fd):
    """V3D 7.1.<patch>: the hub's fourth identity word, bits 8 to 15, as the kext reads it"""
    p = GetParam(param=V3D_PARAM_V3D_HUB_IDENT3)
    fcntl.ioctl(fd, DRM_IOCTL_V3D_GET_PARAM, p)
    return (p.value >> 8) & 0xff


def main():
    if len(sys.argv) >= 2 and sys.argv[1] == "patch":
        print(patch(open_v3d()))
    elif len(sys.argv) >= 3 and sys.argv[1] == "base":
        size = int(sys.argv[2], 0)
        fd = open_v3d()
        _, base, _ = buffer(fd, size)
        print("0x%x" % base)
    elif len(sys.argv) >= 4 and sys.argv[1] == "run":
        size = int(sys.argv[2], 0)
        fd = open_v3d()
        # A job is for one revision of the GPU: 7.1.10 has fields of the shader's record in other places than 7.1.7, and hangs at them
        # (three of 103 jobs did). So each job says which ("# gpu 7.1.<patch>"), and none is run unless all are for this one.
        own = "# gpu 7.1.%d" % patch(fd)
        others = [path for path in sys.argv[3:] if own not in open(path).read().splitlines()]
        if others:
            sys.exit("gpu-linux: nothing was run: %d of %d jobs do not say that they are for this GPU (%s): make them with V3DPATCH=%s" % (
                len(others), len(sys.argv) - 3, own[2:], own.rsplit(".", 1)[1]))
        handle, base, memory = buffer(fd, size)
        print("gpu-linux: a buffer of 0x%x bytes at 0x%x" % (size, base))
        # in the order the process gave them to the GPU, render and compute alike ("# order <n>"); as named, without it
        def order(path):
            for line in open(path):
                if line.startswith("# order "):
                    return (0, int(line.split()[2]), path)
            return (1, 0, path)
        for path in sorted(sys.argv[3:], key=order):
            print("%s: %s" % (os.path.basename(path), run(fd, handle, base, memory, size, path)), flush=True)
            if TOOK[0] >= SLOW:
                sys.exit("gpu-linux: STOPPED after this job, which took %.0f us: the GPU may have hung. No more jobs are run" % TOOK[0])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
