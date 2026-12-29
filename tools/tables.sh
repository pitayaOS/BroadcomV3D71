#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# tables.sh <soft.dylib>: functions called by tables (tools/tables.m, tools/tables.metal), by this Mac's GPU and by our plug-in on the V3D in software (tools/soft/build.sh makes
# it): each line of what they print has to be the same. V3DALLOW without V3DC_FUNCTION_TABLES (16): what a program gets while there are none.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,8p' "$0"; exit 2; }
work="$(mktemp -d "${TMPDIR:-/tmp}/tables.XXXXXX")"; trap 'rm -rf "$work"' EXIT
xcrun clang -mmacosx-version-min=26.0 -arch arm64 -O1 -fobjc-arc -fmodules -Wall -Wextra -Wno-unguarded-availability-new -framework Foundation -framework Metal tools/tables.m "$1" -o "$work/tables"
V3DREAL=1 perl -e 'alarm 60; exec @ARGV' "$work/tables" tools/tables.metal > "$work/mac.txt" 2> "$work/mac.log" || { echo "tables: FAILED: this Mac's GPU"; cat "$work/mac.log"; exit 1; }
export V3DCACHE="${V3DCACHE:-}" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" V3DALLOW="${V3DALLOW:-1055351}"
perl -e 'alarm 100; exec @ARGV' "$work/tables" tools/tables.metal > "$work/ours.txt" 2> "$work/ours.log" || { echo "tables: FAILED: ours ended early"; tail -5 "$work/ours.log"; exit 1; }
lines="$(wc -l < "$work/mac.txt" | tr -d ' ')"
if ! diff "$work/mac.txt" "$work/ours.txt" | cut -c1-230; then echo "tables: FAILED: not as with this Mac's GPU"; [ -z "${V3DLOG:-}" ] || cat "$work/ours.log"; exit 1; fi
[ "$lines" -ge 20 ] && [ "$(tail -1 "$work/ours.txt")" = end ] || { echo "tables: FAILED: only $lines lines"; exit 1; }
echo "tables: $lines lines as with this Mac's GPU"
