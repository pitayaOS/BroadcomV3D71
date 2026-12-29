#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# patches.sh [<seed> <count>]: functions that run after tessellation, compiled for the V3D and run in build/qpu-run, against this Mac's own GPU
# (tools/patches.m says how). Needs the built plug-in, whose compiler it takes. What fails keeps its jobs in
# build/patches-work; JOBS: how many run at once; V3DBUNDLE: another plug-in.
set -euo pipefail; cd "$(dirname "$0")/.."
seed="${1:-1}" count="${2:-240}" jobs="${JOBS:-3}"; work=build/patches-work
rm -rf "$work"; mkdir -p "$work"
bash tools/qpu-run.sh
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/patches.metallib" tools/patches.metal
python3 tools/metallib.py "$work/patches.metallib" "$work" > /dev/null
xcrun clang -fobjc-arc -fmodules -O1 -g -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/patches.m -o build/patches
wrong=0 share=$(((count + jobs - 1) / jobs)) pids=()
for ((j = 0; j < jobs; j++)); do
    mkdir "$work/$j"; ln -s ../patches.metallib "$work/$j/"; for f in "$work"/*.bc; do ln -s "../$(basename "$f")" "$work/$j/"; done
    # and a third of them once more, with the functions as the first run kept them in files
    { nice -n 10 build/patches "$work/$j" $((seed + j * share)) "$share" && nice -n 10 build/patches "$work/$j" $((seed + j * share)) $(((share + 2) / 3)) kept; } & pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid" || wrong=1; done
exit "$wrong"
