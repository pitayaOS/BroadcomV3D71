#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# parts.sh [<folder>]: dispatches that are more than one job of the GPU's (tools/parts.m): every thread's places and counts, as this Mac's GPU
# has them and as build/qpu-run computes our jobs. Memory of a job is full of 0xa5 first. PI=<user@address> (tools/pi.sh): on the V3D of a Pi under Linux instead.
# Needs tools/build-plugin.sh and tools/qpu-run.sh.
set -euo pipefail; cd "$(dirname "$0")/.."
work="${1:-$(mktemp -d "${TMPDIR:-/tmp}/parts.XXXXXX")}"; mkdir -p "$work/reference"
[ -n "${1:-}" ] || trap 'rm -rf "$work"' EXIT
build/parts --system "$work" > "$work/shapes.txt"
base=0x8000000; patch=7
if [ -n "${PI:-}" ]; then
    . tools/pi.sh
    ssh -o BatchMode=yes "$PI" "mkdir -p broadcomv3d71"; scp -o BatchMode=yes -q tools/gpu-linux.py "$PI:broadcomv3d71/gpu-linux.py"
    base="$(ssh -o BatchMode=yes "$PI" "python3 broadcomv3d71/gpu-linux.py base 0x4000000")"; patch="$(ssh -o BatchMode=yes "$PI" "python3 broadcomv3d71/gpu-linux.py patch")"
fi
wrong=0; shapes=0
one() { # <name> <V3DPART>
    local jobs="$work/$1"; rm -rf "$jobs"; mkdir -p "$jobs"
    [ "$2" = 0 ] || export V3DPART="$2"
    SHAPE="$1" V3DSTALE=1 V3DLISTS="$jobs" V3DCACHE="${V3DCACHE:-}" V3DBASE="$base" V3DPATCH="$patch" build/parts build/BroadcomV3D71MTLDriver.bundle "$work" > "$jobs/log.txt" 2>&1
    [ -n "${PI:-}" ] || QPURUN_STRICT=1 QPURUN_CHAIN=100000 build/qpu-run "" "$jobs"/compute-*.txt >> "$jobs/log.txt" 2>&1
}
while read -r _ name part; do
    if [ -n "${PI:-}" ]; then (one "$name" "$part") < /dev/null; SIZE=0x4000000 tools/linux-gpu.sh "$work/$name" >> "$work/$name/log.txt" 2>&1 < /dev/null || true
    else (one "$name" "$part") & fi
done < <(grep '^shape ' "$work/shapes.txt")
wait
while read -r _ name part; do
    shapes=$((shapes + 1)); count=$(find "$work/$name" -name 'compute-*.txt' | wc -l | tr -d ' '); last=$(printf '%s/compute-%03d.txt.buffer0.raw' "$work/$name" $((count - 1)))
    if grep -q "which is no multiple of that" "$work/$name/log.txt"; then echo "parts: $name: FAILED: $(grep -m 1 "which is no multiple of that" "$work/$name/log.txt")"; wrong=$((wrong + 1))
    elif [ "$count" -gt 1 ] && cmp -s "$last" "$work/reference/$name.raw"; then echo "parts: $name: right, $count jobs"
    else echo "parts: $name: FAILED ($count jobs): $(cmp "$last" "$work/reference/$name.raw" 2>&1 | head -1 | sed 's,.*/,,') $(tail -1 "$work/$name/log.txt")"; wrong=$((wrong + 1)); fi
done < <(grep '^shape ' "$work/shapes.txt")
echo "parts: $shapes shapes, $wrong wrong"; [ "$wrong" = 0 ]
