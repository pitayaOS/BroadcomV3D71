#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# coversrandom.sh <soft.dylib> <seed> <count> | <soft.dylib> written: random fragment functions (tools/coversrandom.py) over noise in the software V3D, whose tiles have loud numbers in them
# where nothing was loaded, or some twenty written by hand, each with a thing that a number known beforehand may change: as the driver has them, with only the loads that it takes for needed, a
# frame that ends with the draws, and without colours that no draw touches; the same with programs for known numbers from the first draw on; and with every load, the whole frame and all colours.
# All three must be the same bytes. CHIP=7 for the older V3D. EXACT=1: functions that are compiled without fast math. WIDER=1 and what goes with it: tools/coversrandom.py. ODD=<a sum>: a V3D
# that calculates otherwise where a real one may (V3DSOFTODD, tools/qpu-run.c). 255 is all of it. (Of 4,000 wide ones
# two relied on one thing, 128: with a number that is none among the known ones, the sign of what is stored for it.) LISTS=1 says besides how many groups of tiles were loaded.
#
set -euo pipefail; unset V3DKNOWNNOW V3DKNOWN; cd "$(dirname "$0")/.."; [ $# = 3 ] || [ "${2:-}" = written ] || { sed -n '6,12p' "$0"; exit 2; }
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; work="build/coversrandom/s$2"; mkdir -p "$work"
if [ "$2" = written ]; then python3 tools/coversrandom.py written "$work"; else python3 tools/coversrandom.py make "$work" "$2" "$3"; fi
xcrun metal -w ${EXACT:+-fno-fast-math} -mmacosx-version-min=26.0 -o "$work/covers.metallib" "$work"/*.metal
[ build/coversrandom/run -nt tools/coversrandom.m ] || xcrun clang -fobjc-arc -O1 -Wall -Wextra -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/coversrandom.m -o build/coversrandom/run
run() { # <name> <what the environment has>...
    local name="$1"; shift
    if [ -n "${LISTS:-}" ]; then mkdir -p "$work/$name.lists"; set -- "$@" V3DLISTS="$PWD/$work/$name.lists"; fi
    env "$@" V3DSOFTPOISON=1 V3DSOFTODD="${ODD:-0}" V3DLOG=1 V3DPATCH="${CHIP:-10}" V3DCACHE= V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" build/coversrandom/run "$work" "$name" 2> "$work/$name.log" || echo "coversrandom: FAILED: $name"
}
run loads V3DLOADS=1 V3DFRAME=0 V3DIDLE=0 V3DKNOWN=0 & run covers V3DCOVERED=2 V3DKNOWN=0 & run known V3DCOVERED=2 V3DKNOWNNOW=1 & wait
failed=0
python3 tools/coversrandom.py compare "$work" covers loads || failed=1
python3 tools/coversrandom.py compare "$work" known loads || failed=1
echo "programs for known numbers: $(grep -c 'with known numbers' "$work/known.log" || true)"
if [ -n "${LISTS:-}" ]; then for name in loads covers known; do echo "$name: $(python3 tools/loads.py "$work/$name.lists"/job-*.txt | tail -1)"; done; fi
exit $failed
