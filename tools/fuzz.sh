#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# fuzz.sh <folder> <seed> <count>: random kernels (tools/fuzz.py) on this Mac's GPU and, through the plug-in, with PI=<user@address> (tools/pi.sh) on the V3D of a Pi
# under Linux; every word that they wrote compared. The files stay in the folder: a kernel k<seed>_<n> that fails is in fuzz.metal.
# "fuzz.sh here <folder> <seed> <count>" makes and compiles all for both, and runs none on a Pi: refusals and slow ones show already.
# "fuzz.sh sim <folder> <seed> <count>", or without PI, runs them in build/qpu-run instead (tools/qpu-run.sh), which knows the V3D's instructions, and says
# besides where a program stores something that nobody defined.
# Seeds 1, 2, 3 and 11 with 300 kernels each find the faults that changes 8, 9 and 10 of compiler/mesa.patch mend: run them after each new Mesa.
# Eleven of their kernels differ all the same (k1_238, k1_275, k2_20, k2_35, k2_84, k2_280, k3_2, k3_6, k3_73, k3_205, k11_265, on an M4 Max): there it is
# this Mac's GPU that is wrong, says tools/fuzz-cpu.py, which computes them on the CPU. Ask it about each new one.
# GROUPED=1: with what SIMD groups of 32 threads do together (tools/fuzz.py), and threadgroups of up to 1,024 threads.
# Needs tools/build-plugin.sh.
set -euo pipefail; cd "$(dirname "$0")/.."
here=; sim=; case "${1:-}" in here) here=1; shift;; sim) here=1; sim=1; shift;; *) [ -n "${PI:-}" ] || { here=1; sim=1; };; esac
[ $# = 3 ] || { sed -n 5,11p "$0"; exit 2; }
[ -n "$here" ] || . tools/pi.sh
work="$1"; mkdir -p "$work"; rm -rf "$work/reference" "$work/jobs"; mkdir -p "$work/reference" "$work/jobs"
python3 tools/fuzz.py make "$work" "$2" "$3"
xcrun metal -mmacosx-version-min=26.0 -w -o "$work/fuzz.metallib" "$work/fuzz.metal"
build/fuzz --system "$work" > "$work/system.txt"; ! grep refused "$work/system.txt" || true
base=0x19f5000; patch=7
if [ -z "$here" ]; then
    ssh -o BatchMode=yes "$PI" "mkdir -p broadcomv3d71"; scp -o BatchMode=yes -q tools/gpu-linux.py "$PI:broadcomv3d71/gpu-linux.py"
    base="$(ssh -o BatchMode=yes "$PI" "python3 broadcomv3d71/gpu-linux.py base 0x8000000")"
    patch="$(ssh -o BatchMode=yes "$PI" "python3 broadcomv3d71/gpu-linux.py patch")"
fi
V3DLOG=1 V3DCACHE="${V3DCACHE:-}" V3DBASE="$base" V3DPATCH="$patch" build/fuzz build/BroadcomV3D71MTLDriver.bundle "$work" > "$work/jobs.txt" 2> "$work/log.txt"
grep slow "$work/jobs.txt" || true
if [ -n "$sim" ]; then
    printf '%s\0' "$work"/jobs/compute-*.txt | QPURUN_STRICT=1 xargs -0 -P 6 -n 12 build/qpu-run "" > "$work/sim.txt" 2>&1 || true
    python3 tools/fuzz.py names "$work" < "$work/sim.txt"; python3 tools/fuzz.py compare "$work"; exit
fi
if [ -n "$here" ]; then grep refused "$work/jobs.txt" || true; echo "fuzz: $(grep -c '^job' "$work/jobs.txt") of $3 kernels ready"; exit; fi
tools/linux-gpu.sh "$work/jobs" > "$work/pi.txt" 2>&1 || { tail -5 "$work/pi.txt"; exit 1; }
grep -E "done in ([4-9][0-9]{5}|[0-9]{7,}) us|Errno" "$work/pi.txt" || true
python3 tools/fuzz.py compare "$work"
