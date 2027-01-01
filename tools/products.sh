#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# products.sh <soft.dylib> [every]: products of matrices by kernels of many forms (tools/products.py), with our plug-in and the V3D in software, beside this Mac's GPU, byte for byte; and what
# 16 threads execute for it: instructions, lookups, lines of 64 bytes that the lookups need, and switches of thread, each of which waits for lookups. Their sum as clocks of a slice, as
# measured for kernels with barriers (tools/waits.m), may not grow: LIMIT (11000; it is 10,553 for a fifth of them and 10,672 for all). [every]: only each so-manieth kernel, 5 by default (a minute); 1: all 1368. KEEP=<file>: a line for each
# kernel, to compare two versions with tools/products-beside.py. V3DBUNDLE, V3DALLOW: another plug-in, other switches.
export V3DQUICK=0 # (it counts what the best program costs, and not the first one of a kernel that takes long to compile: tools/quick.sh)
set -u; cd "$(dirname "$0")/.." || exit 1
soft="${1:-build/soft/soft.dylib}"; case "$soft" in /*) ;; *) soft="$PWD/$soft";; esac
every="${2:-5}"; out="$(mktemp -d "${TMPDIR:-/tmp}/products.XXXXXX")" || exit 1; mkdir "$out/mac" "$out/ours"
trap 'rm -rf "$out"' EXIT
python3 -I tools/products.py > "$out/products.metal" && xcrun metal -w -std=metal3.1 -mmacosx-version-min=15.0 -o "$out/products.metallib" "$out/products.metal" || exit 1
xcrun clang -fobjc-arc -fmodules -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Metal -framework Foundation -o "$out/products" tools/products.m || exit 1
"$out/products" "$out/products.metallib" "$out/mac" 0 "$every" > "$out/mac.txt" 2> "$out/mac.err" || { echo "products: FAILED: this Mac's GPU: $(tail -1 "$out/mac.err")"; exit 1; }
part() { # a fourth of them, one process for all, and then what each job executes
    mkdir "$out/jobs$1"
    V3DLOG=1 V3DPATCH="${V3DPATCH:-7}" V3DBASE=0x1000 V3DCACHE= V3DLISTS="$out/jobs$1" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" \
        "$out/products" "$out/products.metallib" "$out/ours" $(($1 * every)) $((4 * every)) > "$out/ours$1.txt" 2> "$out/ours$1.err" || return
    local jobs=("$out/jobs$1"/compute-*.txt) n=0 name
    while read -r name; do
        [ "$name" = end ] || echo "$name $(QPURUN_STEPS=1 build/qpu-run sim. "${jobs[$n]}" 2>&1 | grep -o 'for each 16 threads.*' | tr -c '0-9.\n' ' ')"; n=$((n + 1))
    done < "$out/ours$1.txt" > "$out/count$1.txt"
}
part 0 & part 1 & part 2 & part 3 & wait
python3 -I - "$out" "${KEEP:-}" "${LIMIT:-11000}" <<'P'
import glob, os, sys
out, keep, limit = sys.argv[1], sys.argv[2], float(sys.argv[3])
names = open(out + "/mac.txt").read().split()[:-1]
counts = {l.split()[0]: [float(x) for x in l.split()[1:]] for f in glob.glob(out + "/count?.txt") for l in open(f)}
wrong = [n for n in names if not os.path.exists(f"{out}/ours/{n}") or open(f"{out}/ours/{n}", "rb").read() != open(f"{out}/mac/{n}", "rb").read()]
strange = [n for n in names if len(counts.get(n, [])) != 7]
if strange:
    print(f"products: FAILED: not counted: {len(strange)}, {strange[0]}: {counts.get(strange[0])}"); sys.exit(1)
rows = {}
for n in names:  # (16, the threads begun, instructions, lookups, words, lines, switches)
    _, _, steps, lookups, _, lines, switches = counts[n]
    rows[n] = (steps + 9 * lookups + 5.4 * lines, steps, lookups, lines, switches)
if keep:
    open(keep, "w").write("".join("%s %d %d %d %d %d\n" % (n, *rows[n]) for n in names))
mean = [sum(r[k] for r in rows.values()) / len(rows) for k in range(5)]
said = "%d kernels, for each 16 threads %.0f clocks of %.0f instructions, %.0f lookups, %.0f lines; %.0f switches" % (len(names), *mean)
if wrong:
    print(f"products: FAILED: {len(wrong)} of {len(names)} are wrong: {' '.join(wrong[:4])}"); sys.exit(1)
if limit and mean[0] > limit:
    print(f"products: FAILED: {said}: more than {limit:.0f}"); sys.exit(1)
print("products: ok, " + said)
P
bad=$?; rm -rf "$out"; exit $bad
