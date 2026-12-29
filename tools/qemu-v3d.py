#!/usr/bin/env python3
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0

"""qemu-v3d.py <kernel collection> <log> [--gpu pi5|absent|small] [--cpus n] [--args "..."]: boots it in QEMU with a GPU made of memory.

QEMU has no V3D. A page of RAM with the right numbers in it is enough for the hub, the core and the reset line. Not for the power controller (sms): it takes a command, and
its state is 0 again when that is done, while RAM would keep the command for ever. The machine's second flash chip, which is empty, reads 0 whatever is written, as a
controller that is done at once:
  pi5     the identity of a Pi 5's GPU. The kext must start, and its self-test must time out, as memory runs no jobs.
  absent  zeros where the identity should be. It must refuse.
  small   a device tree whose power controller block is too small. It must not read past it.

There is no firmware either, so nothing here asks for the GPU's clock. The boot itself is the work of ../Shared/qemu.py, which is not in
this repository."""
import argparse
import os
import re
import struct
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(ROOT, "../Shared"))
import qemu

# RAM that neither the harness nor the kernel uses: an ordinary kernel starts at 0x43000000. One that takes the low memory starts at 0x83000000 and owns 0x40200000 to 0x7a000000:
# for that LOWMEM=1. (The wrong one of the two is memory that macOS gives away: a panic in pmap_assert_free, some minutes after the login.)
BASE = 0x82000000 if os.environ.get("LOWMEM") == "1" else 0x42000000
HUB, CORE0, _, PM = (BASE + 0x4000 * n for n in range(4))
SMS = 0x04000000 # virt.flash1

EXPECT = {
    "pi5": r"BroadcomV3D71: V3D 7\.1\.7, 1 core, 4 slices, 16 QPUs, 36-bit virtual and 36-bit physical addresses, 0 KiB for vertices, 0 MHz(?s:.*)"
           r"self-test failed at running a job: I/O timeout; address 0x0, core status 0x0, queue status 0x0; 0 core and 0 hub interrupts",
    "absent": r"BroadcomV3D71: the GPU does not start: its identity failed at try 5, the last: unsupported function",
    "small": r"BroadcomV3D71: register block 2 is too small",
}


def registers(gpu):
    image = bytearray(0x4000 * 4)
    values = {HUB + 0x08: 0x42554856, HUB + 0x0C: 0x00040117, HUB + 0x10: 0x100, HUB + 0x14: 0x700, HUB + 0x1238: 0x660,
              CORE0: 0x07443356, CORE0 + 0x04: 0x1441}
    if gpu != "absent":
        for at, value in values.items():
            struct.pack_into("<I", image, at - BASE, value)
    return image


def node(gpu):
    cells = lambda *ranges: " ".join(f"{a:#x} 0x0 {s:#x} 0x0" for a, s in ranges)
    text = open(os.path.join(ROOT, "board/v3d.dtsi")).read()
    sizes = [(HUB, 0x4000), (CORE0, 0x4000), (SMS, 0x10 if gpu == "small" else 0x700), (PM, 0x1000)]
    text, n = re.subn(r"registers = <.*?>;", f"registers = <{cells(*sizes)}>;", text, flags=re.S)
    assert n == 1
    return text


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("kernel")
    ap.add_argument("log")
    ap.add_argument("--gpu", choices=EXPECT, default="pi5")
    ap.add_argument("--timeout", type=int, default=60)
    ap.add_argument("--cpus", type=int, default=1)
    ap.add_argument("--args", default="", help="more boot arguments")
    opt = ap.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        image = os.path.join(tmp, "v3d")
        open(image, "wb").write(registers(opt.gpu))
        story = qemu.run(opt.kernel, opt.log, nodes=[node(opt.gpu)], cpus=opt.cpus, args=f"cpus={opt.cpus} {opt.args}".strip(), timeout=opt.timeout,
                         qemu_args=["-device", f"loader,file={image},addr={BASE:#x},force-raw=on"])
    for line in story.splitlines():
        if re.search(r"BroadcomV3D71|panic\(|hello", line):
            print("   ", line[:200])
    ok = re.search(EXPECT[opt.gpu], story) and "panic(" not in story and "pid 1" in story
    print(f"{opt.gpu}, {opt.cpus} CPU: {'ok' if ok else 'FAILED, see ' + opt.log}")
    sys.exit(not ok)


if __name__ == "__main__":
    main()
