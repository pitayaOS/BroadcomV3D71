#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# borders.sh <soft.dylib> [<case>...]: samplers whose border has a colour of the program's own (tools/borders.m), with our plug-in on the V3D in software, as a 7.1.10 and as a 7.1.7: every number
# against one that the processor works out. Then the kernels that look at the nearest pixel once more in build/qpu-run, which has a texture unit of its own. Nothing is asked of this Mac's GPU.
# What it does not show is whether a V3D puts such a colour through the texture's swizzle as Mesa's source has it: that says the scene border-orders of tools/visit/plan.txt on a Pi.
#
set -euo pipefail; cd "$(dirname "$0")/.."; [ $# -ge 1 ] || { sed -n '6,8p' "$0"; exit 2; }
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; shift; work=build/borders; mkdir -p "$work"; failed=0
xcrun clang -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal tools/borders.m "$soft" -o "$work/borders"
export V3DCACHE="${V3DCACHE:-}" V3DLOG=1 V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" V3DSTALE="${V3DSTALE:-5a}"
for chip in 10 7; do
    V3DPATCH=$chip "$work/borders" - "$@" > "$work/$chip.txt" 2> "$work/$chip.log" || failed=1
    grep -q "^on .*V3D" "$work/$chip.txt" && grep -q "^borders: .* 0 wrong" "$work/$chip.txt" || { echo "borders: FAILED: patch $chip"; grep FAILED "$work/$chip.txt" | head -8; tail -1 "$work/$chip.log"; failed=1; }
done
if [ $# = 0 ]; then
    [ "$(tail -1 "$work/10.txt")" = "borders: 8 cases, 0 wrong" ] || { echo "borders: FAILED: not all 8 cases ran"; failed=1; }
    bash tools/qpu-run.sh; lists="$(mktemp -d "$PWD/$work/lists.XXXXXX")"
    V3DBASE=0x1000 V3DLISTS="$lists" "$work/borders" "$lists" orders floats > /dev/null 2>&1 || failed=1
    # (five kernels a case; the last of "orders" mixes pixels, which build/qpu-run does not. In "floats" the function itself does)
    for n in 000 001 002 003 005 006 007 008 009; do build/qpu-run sim. "$lists/compute-$n.txt" > "$lists/$n.log" 2>&1 || { echo "borders: FAILED: qpu-run, kernel $n: $(head -1 "$lists/$n.log")"; failed=1; }; done
    python3 -I - "$lists" <<'P' || failed=1
import sys
PICTURE, wrong = 16 * 16 * 16, 0
for n in 0, 1, 2, 3, 5, 6, 7, 8, 9:
    k, whole = n % 5, open(f"{sys.argv[1]}/{('orders', 'floats')[n // 5]}.raw", "rb").read()
    ours = whole[(5 + k) * PICTURE:(6 + k) * PICTURE]
    try: theirs = open(f"{sys.argv[1]}/compute-{n:03}.txt.sim.buffer1.raw", "rb").read()[k * PICTURE:(k + 1) * PICTURE]
    except OSError: theirs = b""
    if ours != theirs or not any(ours): wrong += 1; print(f"borders: FAILED: kernel {n} has other numbers in build/qpu-run than on the V3D in software")
sys.exit(wrong != 0)
P
fi
[ $failed = 0 ] && echo "borders: ok" || { echo "borders: FAILED"; exit 1; }
