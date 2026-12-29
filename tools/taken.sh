#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# taken.sh [<seed> [<cases>]]: work by chance, by this Mac's GPU and by our plug-in with the V3D in software behind it (tools/soft), and whether the numbers are the same:
#   tools/soft/taken.m   textures of all compressed formats and some others: kinds, sizes, levels, layers, heaps, views, every way in and out, read and filtered; atomic operations on textures
#   tools/soft/tests.m   passes in which depth, stencil, given-up pixels, a function's own depth and mask, early tests, writes besides and counters meet
# Without a seed the same two hundred of each. CASE=<number>: that one alone, and tests.m with DRAWS=<n> only its first draws. V3DBUNDLE=<another plug-in>. This Mac's numbers go when it is done.
set -euo pipefail; cd "$(dirname "$0")/.."; out="$PWD/build/soft"; seed="${1:-1}"; cases="${2:-200}"
export V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" V3DCACHE="${V3DCACHE:-}"
for file in tools/soft/*.[mch] tools/soft/*.cpp tools/qpu-run.c tools/programs/pretend.m; do [ "$out/nets" -nt "$file" ] || { bash tools/soft/build.sh > /dev/null; break; }; done
work=build/soft/numbers; mkdir -p "$work"; trap 'find build/soft/numbers -name "*.numbers" -delete' EXIT; code=0
for tool in taken tests; do
    [ "$out/$tool" -nt "tools/soft/$tool.m" ] && [ "$out/$tool" -nt "$out/soft.dylib" ] \
        || xcrun clang -O1 -g -fobjc-arc -Wall -Wextra -Wno-unused-parameter -framework Foundation -framework Metal "tools/soft/$tool.m" "$out/soft.dylib" -o "$out/$tool"
    V3DREAL=1 "$out/$tool" "$work" "$seed" "$cases" > "$work/mac.txt" || { echo "taken.sh: FAILED on this Mac's own GPU"; grep FAILED "$work/mac.txt" | head -5; code=1; continue; }
    "$out/$tool" "$work" "$seed" "$cases" > "$work/ours.txt" 2> "$work/log.txt" || code=1
    tee "$out/$tool.txt" < "$work/ours.txt"
    grep -q "cases as this Mac's GPU has them, on .*V3D" "$work/ours.txt" || { echo "taken.sh: FAILED: $tool did not end, or not on our device: $(tail -1 "$work/log.txt")"; code=1; }
done
exit "$code"
