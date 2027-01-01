#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# reuse.sh <soft.dylib> [<first seed>] [<seeds>] [<steps>]: tools/reuse.m with the V3D in software: random work with memory that is made, let go of and used again, beside an account of what is in it.
# Four ways side by side, each with one thread and with three. PLANTED=1: with a mistake in the account, which has to be seen.
set -euo pipefail
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; first="${2:-1}" seeds="${3:-6}" steps="${4:-1500}"; cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/reuse.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun clang -O1 -g -fobjc-arc -fmodules -Wall -Wno-unused-value -framework Foundation -framework Metal -framework IOSurface -o "$work/reuse" tools/reuse.m
one() { # <name> <setting>... (perl is the system's, which loses DYLD_INSERT_LIBRARIES: so it is set in there)
    local name="$1" seed threads code; shift
    for ((seed = first; seed < first + seeds; seed++)); do
        threads=$((seed % 2 * 2 + 1)) code=0
        env ${PLANTED:+REUSEBREAK=1} "$@" V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" perl -e '$ENV{DYLD_INSERT_LIBRARIES} = shift; alarm 200; exec @ARGV' "$soft" "$work/reuse" "$seed" "$steps" "$threads" \
            > "$work/$name.$seed.txt" 2> "$work/$name.$seed.log" || code=$?
        grep -q "^soft: .* jobs, 0 failed" "$work/$name.$seed.log" || { echo "$name, seed $seed: jobs that the GPU cannot do: $(grep -m1 "^soft: job .*[^e]$" "$work/$name.$seed.log" | cut -c1-200)"; touch "$work/bad"; }
        [ $code = 0 ] || { echo "$name, seed $seed, $threads threads: exit $code"; { grep WRONG "$work/$name.$seed.txt" || true; } | head -4; touch "$work/bad"; }
    done
    echo "$name: $(cat "$work/$name".*.txt | sed -nE 's/.*threads: ([0-9]+) things looked at.*/\1/p' | awk '{s += $1} END {print s + 0}') things looked at, $(grep -h "^soft: .* jobs" "$work/$name".*.log | awk '{s += $2; f += $4} END {print s " jobs, " f " failed"}')"
}
one plain V3DSTALE=5a V3DSOFTCACHES=1 & one own V3DOWNMEMORY=1 V3DSOFTAGAIN=1 V3DSOFTFILL=0 V3DKNOWNNOW= V3DCACHED=2 & one forced V3DROWS=2 V3DSTRAIGHT=2 V3DCOPIED=2 V3DJOINED=1 V3DWAITS=3 V3DSTALE=a5 V3DSOFTCACHES=1 V3DSOFTAGAIN=1 & one refused REUSENONE=1 V3DSTALE=5a V3DSOFTMOVES=1 & wait
[ ! -e "$work/bad" ] && echo "reuse: ok, four ways, $seeds seeds from $first" || { echo "reuse: FAILED ($work)"; exit 1; }
