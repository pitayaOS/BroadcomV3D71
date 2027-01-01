#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# functions.sh [<folder>]: the functions of Metal's standard library, and what else its language has, one by one (tools/functions.py has the
# table): on this Mac's GPU and, through the plug-in, in build/qpu-run (as SIM=1) or, with PI=<user@address> (tools/pi.sh), on the V3D of a Pi under
# Linux; the numbers compared. The files stay in the folder. MACOS: the version that they are compiled for (26.0; 15.0 has another form of some calls, as the programs of
# others have). HERE=1: only up to the jobs, for whether all are translated; SIM=1: and those that build/qpu-run can compute (of
# textures it knows what is said at its head) are computed there and compared; it says how many it left out. SOFT=1, beside SIM=1 or alone: all of them by the plug-in with the whole V3D in
# software (tools/soft), and what is not calculated there either has to be in LEFT_OUT of tools/functions.py, with the reason, or it fails. Needs tools/build-plugin.sh.
# V3DPRIVATE=1: also the kernels with private settings of samplers (the bicubic filter), which can hang a Mac's GPU: only on a Mac that nobody works at.
# REFERENCE=<folder of an earlier run with these>: all of them, and this Mac's numbers from there: nothing runs on its GPU.
# OWN=1: only the kernels that are there in two ways (tools/functions.py: APART, BY_HAND), each compared with the other way, both computed in build/qpu-run: nothing runs on this
# Mac's GPU.
# The kernels fold_... are for SIMD groups of 32 and threadgroups of more than 256 threads (compiler/fold.c). V3DALLOW=0x40001: with one part after the other
# wherever that can be. V3DALLOW=0: without all that; kernels made for SIMD groups of 32 have to be refused then.
set -euo pipefail; cd "$(dirname "$0")/.."
[ -z "${REFERENCE:-}" ] || export V3DPRIVATE=1
[ -n "${HERE:-}${SIM:-}${SOFT:-}${PI:-}" ] || SIM=1
[ -n "${HERE:-}${SIM:-}${SOFT:-}" ] || . tools/pi.sh
work="${1:-$(mktemp -d "${TMPDIR:-/tmp}/functions.XXXXXX")}"
[ -n "${1:-}" ] || trap 'rm -rf "$work"' EXIT
mkdir -p "$work/reference" "$work/jobs"; find "$work/jobs" -name 'compute-*' -print0 | xargs -0 rm -f # too many for one call
python3 tools/functions.py make "$work"
compile() {
    xcrun metal -mmacosx-version-min="${MACOS:-26.0}" -w -ferror-limit=0 -c -o "$work/functions.air" "$work/functions.metal" \
        && xcrun metal -mmacosx-version-min="${MACOS:-26.0}" -w -fmetal-math-mode=safe -c -o "$work/safe.air" "$work/safe.metal" \
        && xcrun metal -mmacosx-version-min="${MACOS:-26.0}" -w -c -o "$work/linked.air" "$work/linked.metal" \
        && { [ ! -s "$work/odd.ll" ] || xcrun metal-as -o "$work/odd.air" "$work/odd.ll"; } \
        && xcrun metal -mmacosx-version-min="${MACOS:-26.0}" -o "$work/functions.metallib" "$work/functions.air" "$work/safe.air" "$work/linked.air" $([ ! -s "$work/odd.ll" ] || echo "$work/odd.air")
}
if [ -z "${MACOS:-}" ]; then
    compile
else
    # an older version of the language does not have all of them, a kernel a line: those are left out, and named. Twice, or once more: a kernel that calls a function that is left out compiled before
    for round in 1 2 3 4; do
        ! compile 2> "$work/errors.txt" || break
        [ $round != 4 ] || { echo "functions.sh: it still does not compile: see $work/errors.txt"; exit 1; }
        python3 -I - "$work" <<'END'
import re, sys
folder = sys.argv[1]
lines = open(folder + "/functions.metal").read().split("\n")
wrong = {int(n) for n in re.findall(r"^[^\n]*?functions\.metal:(\d+):\d+: error:", open(folder + "/errors.txt").read(), re.M)}
# what is no kernel and goes too: declarations with a type that the version lacks (bfloat came with macOS 14), and functions that print (with macOS 15). The kernels that name them go with them
names = {n: re.match(r"HEAD(?:OF)?\(t_(\w+)", lines[n - 1]) for n in wrong if lines[n - 1].startswith("HEAD") or not re.search("bfloat|os_log_default", lines[n - 1])}
if not wrong or None in names.values():
    sys.exit("functions.sh: what does not compile is more than kernels: see %s/errors.txt" % folder)
out = {name.group(1) for name in names.values()}
open(folder + "/functions.metal", "w").write("\n".join("" if n + 1 in wrong else line for n, line in enumerate(lines)))
table = open(folder + "/functions.txt").read().splitlines(True)
open(folder + "/functions.txt", "w").write("".join(line for line in table if line.split(None, 1)[0] not in out))
print("functions.sh: %d of %d are not in this version's language: %s" % (len(out), len(table), " ".join(sorted(out))))
END
    done
fi
if [ -n "${OWN:-}" ]; then
    export OWN SIM=1
elif [ -n "${REFERENCE:-}" ]; then
    cmp "$REFERENCE/functions.metal" "$work/functions.metal" || { echo "functions.sh: $REFERENCE is of other kernels"; exit 1; }
    cp -R "$REFERENCE/reference/." "$work/reference/"
else
    build/functions --system "$work"
fi
code=0
if [ -n "${SOFT:-}" ] && [ -z "${OWN:-}" ]; then
    for file in tools/soft/*.[mch] tools/soft/*.cpp tools/qpu-run.c tools/programs/pretend.m; do [ build/soft/nets -nt "$file" ] || { bash tools/soft/build.sh > /dev/null; break; }; done
    xcrun clang -mmacosx-version-min=26.5 -O1 -fobjc-arc -fmodules -framework Foundation -framework Metal -IBroadcomV3D71 -o build/soft/functions tools/functions.m build/soft/soft.dylib
    mkdir -p "$work/whole"; find "$work/whole" -name "*.raw" -delete
    V3DBUNDLE="$PWD/build/BroadcomV3D71MTLDriver.bundle" V3DCACHE="${V3DCACHE:-}" build/soft/functions --soft "$work" > "$work/whole.txt" 2> "$work/whole.log" || { tail -3 "$work/whole.txt"; code=1; }
    python3 tools/functions.py whole "$work" || code=1
    [ -n "${HERE:-}${SIM:-}" ] || exit "$code"
fi
if [ -n "${HERE:-}${SIM:-}" ]; then
    V3DLOG=1 V3DCACHE="${V3DCACHE:-}" V3DBASE=0x8000000 build/functions build/BroadcomV3D71MTLDriver.bundle "$work" > "$work/jobs.txt" 2> "$work/log.txt" || true
    { grep -hE "refused|NOT|FAILED" "$work/jobs.txt" "$work/log.txt" || true; } | sort | uniq -c | sort -rn | head -20 | cut -c1-220
    [ -n "${OWN:-}" ] || echo "functions: $(grep -c "^job " "$work/jobs.txt") of $(grep -c . "$work/functions.txt") translated"
    [ -n "${SIM:-}" ] || exit "$code"
    bash tools/qpu-run.sh > /dev/null
    # the parts of a dispatch (V3DPART=64: four jobs each) one after the other
    [ -z "${V3DPART:-}" ] || export QPURUN_CHAIN=$((256 / V3DPART))
    find "$work/jobs" -name 'compute-*.txt' | awk '{ n = $0; sub(/.*compute-/, "", n); print n + 0, $0 }' | sort -n | cut -d' ' -f2- | tr '\n' '\0' | xargs -0 -P "${CORES:-6}" -n 24 build/qpu-run "" > "$work/sim.txt" 2>&1 || true
    [ -z "${OWN:-}" ] || { python3 tools/functions.py own "$work"; exit; }
    python3 tools/functions.py computed "$work" || code=1
    exit "$code"
fi
ssh -o BatchMode=yes "$PI" "mkdir -p broadcomv3d71"; scp -o BatchMode=yes -q tools/gpu-linux.py "$PI:broadcomv3d71/gpu-linux.py"
size=0x10000000 # 256 MiB: 1,653 functions take 140 MB
base="$(ssh -o BatchMode=yes "$PI" "python3 broadcomv3d71/gpu-linux.py base $size")"
patch="$(ssh -o BatchMode=yes "$PI" "python3 broadcomv3d71/gpu-linux.py patch")"
V3DLOG=1 V3DCACHE="${V3DCACHE:-}" V3DBASE="$base" V3DPATCH="$patch" build/functions build/BroadcomV3D71MTLDriver.bundle "$work" > "$work/jobs.txt" 2> "$work/log.txt"
# Each kernel begins with the memory that its own file has. Without this the runner takes a buffer that is at the same place, and as empty, as the one of the kernel
# before for the same buffer, and leaves that kernel's numbers in it: kernels that do not write all of theirs would be called wrong.
awk '$1 == "job" { printf "%s/compute-%03d.txt\n", folder, next_job; next_job = $2 + 1 }' folder="$work/jobs" "$work/jobs.txt" | while IFS= read -r first; do echo fresh >> "$first"; done
SIZE="$size" tools/linux-gpu.sh "$work/jobs" > "$work/pi.txt" 2>&1 || { tail -5 "$work/pi.txt"; exit 1; }
python3 tools/functions.py compare "$work"
