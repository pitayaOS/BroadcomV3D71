#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# tessellation.sh [<capture>...]: how a draw of patches is divided (BroadcomV3D71MTLDriver/BroadcomV3D71Tessellation.c), against what an Apple M4 Max was seen to
# do, and with numbers that make no sense (tools/tessellation.c). As the plug-in has it, and with AddressSanitizer and UndefinedBehaviorSanitizer. Then once for
# each of some mistakes, put into a copy: the test has to find every one. Needs no Pi and no plug-in; some seconds.
# With captures, in the order of tools/tessellation.py: only compares with them, and prints the digests that tools/tessellation.c has of them.
set -euo pipefail; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/tessellation.XXXXXX")"; trap 'rm -rf "$work"' EXIT
source=BroadcomV3D71MTLDriver/BroadcomV3D71Tessellation.c
flags=(-std=gnu17 -g -Wall -Wextra -Werror -Wshorten-64-to-32 -IBroadcomV3D71MTLDriver)
python3 tools/tessellation.py > "$work/patches.txt"
xcrun clang "${flags[@]}" -O2 -o "$work/fast" tools/tessellation.c & first=$!
xcrun clang "${flags[@]}" -O1 -fsanitize=address,undefined -fno-sanitize-recover=all -o "$work/checked" tools/tessellation.c; wait "$first"
if [ $# != 0 ]; then "$work/fast" --reference "$@" < "$work/patches.txt"; exit; fi
"$work/fast" < "$work/patches.txt"
echo "with AddressSanitizer and UndefinedBehaviorSanitizer:"; "$work/checked" < "$work/patches.txt"

# what is wrong, and how to make it so
mistakes=(
    "a factor that is not rounded before it is 1"   's|rintf(factor \* (float)kOne) / (float)kOne|factor|'
    "a place that is not rounded"                   's|\* side->part + kOne / 2) / kOne|* side->part) / kOne|'
    "the piece that opens is the next one"          's|(1u << highestBit(whole))) + 1 : 0|(1u << highestBit(whole))) + 2 : 0|'
    "a middle piece at the wrong place in a band"   's|return (inner + 1) / 2;|return inner / 2;|'
    "the middle row of cells cut the other way"     's|if (middle >= up) {|if (middle > up) {|'
    "the last triangle begins with another corner"  's|r > 1 ? first + 2 : first + 1, r > 1|r > 0 ? first + 2 : first + 1, r > 1|'
    "two patterns taken for one"                    's|&& memcmp(divided->patterns\[work->last\].factors, factors, bytes) == 0|\&\& work->last != 0|'
    "a run that takes the next pattern too"         's|joins = divided->runCount != 0 .*|joins = divided->runCount != 0;|'
    "the second block numbered as the first"        's|patches->firstPatch + done + i, next - i|patches->firstPatch + i, next - i|'
    "the base instance left out for the factors"    's|((size_t)patches->baseInstance + step) \* patches->instanceStride|(size_t)step * patches->instanceStride|'
    "patches counted in 32 bits"                    's|(uint64_t)patches->firstPatch + patches->patchCount|patches->firstPatch + patches->patchCount|'
    "runs that cost nothing"                        's|(joins ? 0 : kBroadcomV3D71RunBytes)|0|'
    "patterns that cost nothing"                    's|work->bytes += (uint64_t)shape.points.*|(void)0;|'
    "no limit for points"                           's|if (points > kBroadcomV3D71MostRecords)|if (false)|'
    "no limit for patches that are not drawn"       's|(byInstance ? (uint64_t)patches->instances : 1) > |(byInstance ? (uint64_t)patches->instances : 1) < 0 * |'
    "memory that is not checked"                    's|if (moved == NULL) {|if (false) {|'
    "a table that is not given back"                's|^    free(work.table);||'
)
try() { # <number>: with the mistake of that number
    local name="${mistakes[$1]}" copy="$work/mistake-$1.c"
    sed "${mistakes[$1 + 1]}" "$source" > "$copy"
    if cmp -s "$source" "$copy"; then echo "tessellation.sh: FAILED: \"$name\" can no longer be put in: its line has changed"; return 1; fi
    if ! xcrun clang "${flags[@]}" -w -O1 -DTESSELLATION="\"$copy\"" -o "$work/mistake-$1" tools/tessellation.c; then echo "tessellation.sh: FAILED: \"$name\" does not compile"; return 1; fi
    # (a shell of its own, which keeps to itself how the program ended)
    if ("$work/mistake-$1" < "$work/patches.txt" > "$work/mistake-$1.txt" 2>&1; exit $?) 2> /dev/null; then echo "tessellation.sh: FAILED: not found: $name"; return 1; fi
    echo "found: $name: $({ grep -m 1 FAILED "$work/mistake-$1.txt" || echo "the program ends"; } | sed 's/^tessellation: FAILED: //')"
}
trying=(); failed=0
for ((i = 0; i < ${#mistakes[@]}; i += 2)); do try "$i" & trying+=($!); done
for one in "${trying[@]}"; do wait "$one" || failed=1; done
[ "$failed" = 0 ] && echo "tessellation.sh: all right, and every mistake found"
exit "$failed"
