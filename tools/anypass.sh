#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# anypass.sh <soft.dylib> [<seed> [<count>]]: random passes with colours without memory (tools/anypass.m) by the plug-in on the V3D in software, and once more with all their colours (V3DIDLE=0): what is
# kept has to be the same, byte for byte. The V3D in software refuses a program that reads or gives a colour which the pass has not, so that one left out too many cannot go unseen. No GPU of this Mac.
# 100 passes of seed 1 find a plug-in that forgets of what a program reads all but its first colour, or those beyond the third, and one that does not ask what a program may read later.
# KEEP=<folder>: the pictures and what was said stay there.
set -euo pipefail; cd "$(dirname "$0")/.."; soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; seed="${2:-1}"; count="${3:-200}"
work="$(mktemp -d "${TMPDIR:-/tmp}/anypass.XXXXXX")"; trap 'rm -rf "$work"' EXIT; mkdir "$work"/{ours,all,lists,lists-all}
xcrun metal -mmacosx-version-min=26.0 -o "$work/anypass.metallib" tools/anypass.metal
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal tools/anypass.m "$soft" -o "$work/anypass"
export SAY=1 V3DKEYED=1 V3DCACHE="${V3DCACHE:-}" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" V3DSOFTPOISON=1
perl -e 'alarm 280; exec @ARGV' "$work/anypass" "$work/anypass.metallib" "$work/ours" "$seed" "$count" > "$work/ours.txt" 2> "$work/ours.log" || { tail -5 "$work/ours.log"; echo "anypass: FAILED: it ended early"; exit 1; }
V3DIDLE=0 perl -e 'alarm 280; exec @ARGV' "$work/anypass" "$work/anypass.metallib" "$work/all" "$seed" "$count" > "$work/all.txt" 2> "$work/all.log" || { tail -5 "$work/all.log"; echo "anypass: FAILED: it ended early"; exit 1; }
[ -z "${KEEP:-}" ] || cp -R "$work" "$KEEP"
bad=0; for ((n = 0; n < count; n++)); do
    [ -e "$work/all/$n.raw" ] && grep -q "^$n: .*: drawn$" "$work/all.txt" || { echo "NOT DRAWN with all colours: $(grep "^$n: " "$work/all.txt")"; bad=$((bad + 1)); continue; }
    cmp -s "$work/ours/$n.raw" "$work/all/$n.raw" && grep -q "^$n: .*: drawn$" "$work/ours.txt" || { echo "WRONG: $(grep "^$n: " "$work/ours.txt")"; bad=$((bad + 1)); }
done
# and that something is left out at all: the size of the tiles, in the start of the binner's lists of the first 40
for how in "lists 1" "lists-all 0"; do
    read -r into idle <<< "$how"
    V3DIDLE=$idle V3DLISTS="$work/$into" perl -e 'alarm 200; exec @ARGV' "$work/anypass" "$work/anypass.metallib" "$work/$into" "$seed" 40 > /dev/null 2>&1
    for job in "$work/$into"/job-*.txt; do python3 -I tools/lists.py "$job" | grep -m 1 TILE_BINNING_MODE_CFG || true; done > "$work/$into.txt"
done
out="$(paste -d '|' "$work/lists.txt" "$work/lists-all.txt" | awk -F '|' '$1 != $2' | wc -l | tr -d ' ')"
[ "$out" -gt 0 ] || { echo "no colour was left out of any pass"; bad=$((bad + 1)); }
echo "anypass: $([ $bad = 0 ] && echo ok || echo FAILED), $count passes, $bad wrong; in $out of the first 40 the tiles are larger"; [ $bad = 0 ]
