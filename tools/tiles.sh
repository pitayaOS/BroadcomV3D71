#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# tiles.sh <soft.dylib> [<case>...]: functions of tiles, data of functions' own in the tile and a pass's threadgroup memory (tools/tiles.m): the same passes by this Mac's GPU and by our plug-in on
# the GPU in software (tools/soft/build.sh makes it), picture by picture; then what our device answers to what cannot be, against tools/tiles.txt; and what pipelines say of themselves on both.
# V3DBUNDLE=<another plug-in>. KEEP=<folder>: the pictures stay there.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# -ge 1 ] || { sed -n '6,9p' "$0"; exit 2; }
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; shift
work="$(mktemp -d "${TMPDIR:-/tmp}/tiles.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun clang -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations -framework Foundation -framework Metal tools/tiles.m "$soft" -o "$work/tiles"
tiles() { perl -e 'alarm 300; exec @ARGV' "$work/tiles" tools/tiles.metal "$@"; }
export V3DLOG=1 V3DCACHE="${V3DCACHE:-}" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" V3DSTALE="${V3DSTALE:-5a}"
failed=0
V3DREAL=1 tiles "$work/mac" "$@" 2> "$work/mac.txt" || { grep '^tiles: ' "$work/mac.txt"; echo "tiles: FAILED: this Mac's GPU did not draw all"; failed=1; }
tiles "$work/ours" "$@" > /dev/null 2> "$work/ours.txt" || { grep '^tiles: ' "$work/ours.txt"; echo "tiles: FAILED: our device did not draw all"; failed=1; }
grep -q '^tiles: on .*V3D' "$work/ours.txt" || { echo "tiles: FAILED: did NOT run on our device"; failed=1; }
[ -z "${KEEP:-}" ] || { mkdir -p "$KEEP"; cp -R "$work/mac" "$work/ours" "$work/mac.txt" "$work/ours.txt" "$KEEP/"; }
python3 tools/tiles.py "$work/mac" "$work/ours" "$work/ours.txt" || failed=1
if [ $# = 0 ]; then
    tiles --says 2> /dev/null | sed 's/, at: .*/, at: .../' > "$work/says.txt" || true # (the line of the function is as Metal's compiler of today has it)
    [ -z "${KEEP:-}" ] || cp "$work/says.txt" "$KEEP/"
    if diff tools/tiles.txt "$work/says.txt"; then echo "tiles: $(wc -l < "$work/says.txt" | tr -d ' ') answers as they have to be"; else echo "tiles: FAILED: other answers (>) than tools/tiles.txt has (<)"; failed=1; fi
    V3DREAL=1 tiles --asked > "$work/asked-mac.txt" 2> /dev/null || true
    tiles --asked > "$work/asked-ours.txt" 2> /dev/null || true
    if [ -s "$work/asked-mac.txt" ] && diff "$work/asked-mac.txt" "$work/asked-ours.txt"; then echo "tiles: pipelines say of themselves what this Mac's do"; else echo "tiles: FAILED: ours (>) say something else than this Mac's (<)"; failed=1; fi
fi
exit $failed
