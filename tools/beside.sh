#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# beside.sh <soft.dylib>: kernels whose threads read the same places as those beside them, and such that read behind a bounds check (tools/beside.metal), by this Mac's GPU and by our
# plug-in on the V3D in software (tools/soft/build.sh makes it): each line of what they print has to be the same. V3DALLOW: with V3DC_KERNELS_AHEAD (512) unless it says otherwise.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,8p' "$0"; exit 2; }
work="$(mktemp -d "${TMPDIR:-/tmp}/beside.XXXXXX")"; trap 'rm -rf "$work"' EXIT
xcrun clang -mmacosx-version-min=26.0 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal tools/beside.m "$1" -o "$work/beside"
V3DREAL=1 perl -e 'alarm 60; exec @ARGV' "$work/beside" tools/beside.metal > "$work/mac.txt" 2> "$work/mac.log" || { echo "beside: FAILED: this Mac's GPU"; cat "$work/mac.log"; exit 1; }
export V3DCACHE="${V3DCACHE:-}" V3DLOG=1 V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" V3DALLOW="${V3DALLOW:-1055351}"
perl -e 'alarm 300; exec @ARGV' "$work/beside" tools/beside.metal > "$work/ours.txt" 2> "$work/ours.log" || { echo "beside: FAILED: ours ended early"; tail -5 "$work/ours.log"; exit 1; }
[ -z "${KEEP:-}" ] || cp "$work/mac.txt" "$work/ours.txt" "$work/ours.log" "$KEEP"
lines="$(wc -l < "$work/mac.txt" | tr -d ' ')"
if ! diff "$work/mac.txt" "$work/ours.txt" | cut -c1-230; then echo "beside: FAILED: not as with this Mac's GPU"; exit 1; fi
[ "$lines" -ge 400 ] && [ "$(tail -1 "$work/ours.txt")" = end ] || { echo "beside: FAILED: only $lines lines"; exit 1; }
echo "beside: $lines lines as with this Mac's GPU"
