#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# opencl.sh [<kernel>...]: Apple's OpenCL on the driver's device that pretends, without a Pi. Each kernel of tools/opencl/kernels.c runs once on this
# Mac's own GPU and once on ours, whose recorded job build/qpu-run calculates; what they leave in the buffer has to be the same to the bit.
# "image" is made and recorded alone: it mixes pixels, which qpu-run does not. Exit 0: every kernel holds.
# PROCESSOR=1: only those kernels whose results tools/opencl/kernels.c works out by itself too: nothing runs on this Mac's GPU then.
set -euo pipefail; cd "$(dirname "$0")/.."; out=build/opencl; rm -rf "${out:?}"; mkdir -p "$out"
flags=(-Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations -Werror)
xcrun clang "${flags[@]}" -framework OpenCL -o "$out/kernels" tools/opencl/kernels.c
xcrun clang "${flags[@]}" -dynamiclib -fobjc-arc -framework Foundation -framework Metal -framework IOKit -framework CoreGraphics -IBroadcomV3D71 -o "$out/pretend.dylib" tools/opencl/pretend.m
here=(env); [ -z "${PROCESSOR:-}" ] || here=(env PROCESSOR=1); unset PROCESSOR # (only for what is wanted, not for what our device does)
kernels=("$@"); if [ ${#kernels[@]} = 0 ]; then while read -r k; do kernels+=("$k"); done < <("${here[@]}" LIST=1 "$out/kernels" 2>/dev/null); fi
"${here[@]}" "$out/kernels" "${kernels[@]}" > "$out/here.txt" 2> "$out/here.err"
one() {
    local k="$1"; mkdir -p "$out/$k"
    V3DLOG=1 V3DCACHE="${V3DCACHE:-}" V3DBASE=0x1000 V3DLISTS="$PWD/$out/$k" V3DBUNDLE="$PWD/build/BroadcomV3D71MTLDriver.bundle" DYLD_INSERT_LIBRARIES="$PWD/$out/pretend.dylib" \
        "$out/kernels" "$k" > "$out/$k.txt" 2> "$out/$k.err" || true
    build/qpu-run sim. "$out/$k/compute-000.txt" > "$out/$k.sim" 2>&1 || true
    /usr/bin/python3 -I tools/opencl/same.py "$out" "$k" > "$out/$k.said" 2>&1 || true
}
for k in "${kernels[@]}"; do one "$k" & done; wait
for k in "${kernels[@]}"; do cat "$out/$k.said"; done | tee "$out/said.txt"
right=$(grep -c ": holds" "$out/said.txt" || true)
echo "opencl: $right of ${#kernels[@]} kernels hold"; [ "$right" = ${#kernels[@]} ]
