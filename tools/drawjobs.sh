#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# drawjobs.sh [<folder>]: draws of patches all the way through the driver, without a V3D. The scenes "tessellation", and DICE (200) draws by chance, go through the
# plug-in as recorded jobs. tools/drawjobs.py takes their draws out of the jobs' memory, runs their vertex programs in build/qpu-run, fills the
# triangles, and compares the pictures with those that this Mac's GPU draws of the same calls. DIVIDED=1: the jobs of the stand-in instead (tools/patchscenes.sh).
# The scenes "floats" sample 32-bit floats with a filter: their fragment programs run in build/qpu-run, for each pixel. ONLY="floats": one group alone.
# The scenes "attributes" have vertex functions with more attributes than the GPU fetches, and "barycentric" fragment functions that ask
# where in their triangle they are.
# The scenes "overlaps" are draws that choose among viewports one over the other: the order of their triangles shows.
# The scenes "tables" have functions with a large table of numbers, which a program has in its own memory.
# The scenes "lists" are lists of commands made by the processor; those of dispatches, "listedkernels", run in build/qpu-run one after the other.
# SEED (1): which draws by chance. V3DBUNDLE: another plug-in. Needs tools/build-plugin.sh and no Pi; a quarter of a minute.
set -euo pipefail; cd "$(dirname "$0")/.."
work="${1:-$(mktemp -d "${TMPDIR:-/tmp}/drawjobs.XXXXXX")}"; [ $# != 0 ] || trap 'rm -rf "$work"' EXIT
bundle="${V3DBUNDLE:-build/BroadcomV3D71MTLDriver.bundle}"
bash tools/qpu-run.sh
export PATCHDICE="${SEED:-1},${DICE:-200}"
draw() { # <group> <folder> <the arguments of build/scenes before the folder> [<name>=<value>...]
    rm -rf "$work/$2"; mkdir -p "$work/$2"
    env SCENES="$1" "${@:4}" nice -n 10 build/scenes "$3" "$work/$2" > "$work/$2.txt" 2>&1 || { echo "drawjobs.sh: FAILED: $(grep -m 1 FAILED "$work/$2.txt")"; return 1; }
}
wrong=0
for group in ${ONLY:-tessellation morepatches dicedpatches attributes barycentric overlaps floats tables lists}; do
    draw "$group" "$group-mac" --system DIVIDED=0 & first=$!
    draw "$group" "$group-jobs" "$bundle" DIVIDED="${DIVIDED:-0}" V3DTESSELLATION=1 V3DCACHE="${V3DCACHE:-}" V3DBASE=0x1000000 V3DPATCH=10 || wrong=1
    wait "$first" || wrong=1
    nice -n 10 python3 tools/drawjobs.py "$work/$group-jobs" "$work/$group-mac" > "$work/$group.txt" || wrong=1
    grep FAILED "$work/$group.txt" || tail -1 "$work/$group.txt"
done
# lists of dispatches
draw listedkernels listedkernels-mac --system & first=$!
draw listedkernels listedkernels-jobs "$bundle" V3DCACHE="${V3DCACHE:-}" V3DBASE=0x1000 V3DPATCH=10 || wrong=1
wait "$first" || wrong=1
python3 tools/listedkernels.py "$work/listedkernels-jobs" "$work/listedkernels-mac" || wrong=1
# what vertex functions store in buffers, by their programs for sorting
draw stores stores-mac --system & first=$!
draw stores stores-jobs "$bundle" V3DCACHE="${V3DCACHE:-}" V3DBASE=0x1000 V3DPATCH=10 || wrong=1
wait "$first" || wrong=1
python3 tools/drawjobs.py --stores "$work/stores-jobs" "$work/stores-mac" storevertex storeonly storeattribute storeunset storeindexed storeunseen storevertexfound countvertexfound storevertexset countvertexset || wrong=1
# textures written through views that give the channels in another order; textures and samplers chosen by one index
draw orders orders-mac --system & first=$!
draw orders orders-jobs "$bundle" V3DCACHE="${V3DCACHE:-}" V3DBASE=0x1000 V3DPATCH=10 || wrong=1
wait "$first" || wrong=1
python3 tools/orders.py "$work/orders-jobs" "$work/orders-mac" || wrong=1
# colours with their alpha in a picture of its own
draw planes planes-mac --system & first=$!
draw planes planes-jobs "$bundle" V3DCACHE="${V3DCACHE:-}" V3DBASE=0x1000 V3DPATCH=10 || wrong=1
wait "$first" || wrong=1
python3 tools/planes.py "$work/planes-jobs" "$work/planes-mac" || wrong=1
# the base vertex of an indirect draw, which the job finds in the draw's buffer
draw pipelines pipelines-jobs "$bundle" V3DCACHE="${V3DCACHE:-}" V3DBASE=0x1000 V3DPATCH=10 || wrong=1
first=$(grep -n '^bases$' "$work/pipelines-jobs/scenes.txt" | cut -d: -f1)
python3 tools/bases.py "$work/pipelines-jobs/job-$(printf %03d $((first - 1))).txt" "$work/pipelines-jobs/job-$(printf %03d "$first").txt" || wrong=1
# vertex and fragment programs that put values aside into one memory at the same time: qpu-run does not run them side by side, but airc looks at the sizes
mkdir -p "$work/aside-functions" "$work/aside-jobs"
draw aside aside-mac --system & first=$!
draw aside aside-jobs "$bundle" V3DDUMP="$work/aside-functions" V3DCACHE="${V3DCACHE:-}" V3DBASE=0x1000 V3DPATCH=10 || wrong=1
wait "$first" || wrong=1
# what a pixel beside an edge puts aside
QPURUN_HELPERS=1 python3 tools/edges.py "$work/aside-jobs/job-001.txt" "$work/aside-mac/edgeaside.colour0.raw" || wrong=1
python3 tools/edges.py "$work/aside-jobs/job-002.txt" "$work/aside-mac/edgeregisters.colour0.raw" || wrong=1
# what a fragment program starts with, put aside
job=3
for numbers in 40 43 51 56 65 74; do
    python3 tools/edges.py "$work/aside-jobs/job-$(printf %03d "$job").txt" "$work/aside-mac/edgestart$numbers.colour0.raw" || wrong=1
    job=$((job + 1))
done
build/airc "$work/aside-functions/scene_vertex_aside.bc" "$work/aside-functions/scene_aside.bc" > "$work/aside.txt" 2>&1 || true
if grep -q "the pipeline compiles" "$work/aside.txt" && [ "$(grep -cE '^for (fragments|drawing).* [1-9][0-9]* bytes to put aside' "$work/aside.txt")" = 2 ]; then
    echo "aside: both programs put values aside, in parts of one size"
else
    echo "aside: FAILED: $(grep -m 1 FAILED "$work/aside.txt" || echo 'the two functions do not both put values aside')"; wrong=1
fi
exit "$wrong"
