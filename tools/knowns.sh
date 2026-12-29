#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# knowns.sh <soft.dylib>: programs for known arguments (tools/knowns.m) by our plug-in on the V3D in software (tools/soft/build.sh makes it), beside the processor: as the driver
# decides, with such a program at every first dispatch (V3DKNOWNNOW), and without any. For a V3D: copy build/knowns there and run it with the metallib as its argument.
#
set -euo pipefail
unset V3DKNOWNNOW V3DKNOWN # (each run here says it for itself)
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/knowns; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -Itools -o "$work/knowns.metallib" tools/knowns.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/knowns.m -o "$work/knowns"
"$work/knowns" "$work/knowns.metallib" > "$work/here.txt" || { cat "$work/here.txt"; echo "knowns: FAILED on this Mac's own GPU"; exit 1; }
run() { # <name> <what the environment has>...
    local name="$1"; shift
    env "$@" V3DLOG=1 V3DCACHE= V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/knowns" "$work/knowns.metallib" 50 \
        > "$work/ours.$name.txt" 2> "$work/log.$name.txt" || true
}
soft="$1"
run now V3DKNOWNNOW=1 &             # such a program at every first dispatch
run decides V3DPERF=1 V3DSOFTMICROS=20000 &   # as the driver decides, of jobs of 20 ms
run slower V3DPERF=1 V3DSOFTMICROS=20000+500 & # and where each job takes longer than the one before: the second programs seem slower, and have to go again
run off V3DKNOWN=0 V3DSOFTMICROS=20000 &
wait
failed=0
for name in now decides slower off; do
    made="$(grep -c 'with known arguments' "$work/log.$name.txt" || true)"
    echo "$name: $(tail -1 "$work/ours.$name.txt"), $made programs for known arguments"
    grep -q '^knowns: ok' "$work/ours.$name.txt" || failed=1
    case "$name" in
        now) [ "$made" -gt 100 ] ;; decides | slower) [ "$made" -ge 2 ] ;; off) [ "$made" = 0 ] ;;
    esac || { echo "knowns: FAILED: $made programs is not what \"$name\" has to make"; failed=1; }
done
for k in {1..20}; do # a process that ends while the driver compiles beside it
    V3DSOFTMICROS=20000 V3DCACHE= V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/knowns" "$work/knowns.metallib" ends > "$work/ends.txt" 2>&1 \
        || { echo "knowns: FAILED: a process that ended at once, time $k"; cat "$work/ends.txt"; failed=1; }
done
for name in decides slower; do
    said="$(grep -o 'programs for known arguments: made.*' "$work/log.$name.txt" | tail -1)"
    echo "$name: $said"
    thrown="$(sed 's/.*thrown away \([0-9]*\).*/\1/' <<< "$said")"
    for try in 1 2 3; do # (by the time that they take: on a Mac with other work not at every try)
        [ "${thrown:-0}" = 0 ] || break
        [ "$name" = decides ] && run decides V3DPERF=1 V3DSOFTMICROS=20000 || run slower V3DPERF=1 V3DSOFTMICROS=20000+500
        grep -q '^knowns: ok' "$work/ours.$name.txt" || failed=1
        thrown="$(grep -o 'programs for known arguments: made.*' "$work/log.$name.txt" | tail -1 | sed 's/.*thrown away \([0-9]*\).*/\1/')"; echo "$name, once more ($try): $thrown thrown away"
    done
    [ "${thrown:-0}" -gt 0 ] || { echo "knowns: FAILED: \"$name\" has to throw some away, for others or for the time they take"; failed=1; }
done
# and what they are for: a loop with known rounds is written out, so its program is longer for 5 rounds than for 2, and for 9 than for 5.
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/gain.metallib" tools/knowns-gain.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/knowns-gain.m -o "$work/gain"
V3DKNOWNNOW=1 V3DLOG=1 V3DCACHE= V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" DYLD_INSERT_LIBRARIES="$soft" "$work/gain" "$work/gain.metallib" > "$work/log.gain.txt" 2>&1 || failed=1
for name in sums clamped; do
    sizes=(); while IFS= read -r n; do sizes+=("$n"); done < <(sed -nE "s/.*the kernel $name with known arguments.*: ([0-9]+) instructions.*/\1/p" "$work/log.gain.txt")
    echo "gain: $name with 2, 5 and 9 rounds: ${sizes[*]:-nothing} instructions"
    [ "${#sizes[@]}" = 3 ] && [ "${sizes[0]}" -lt "${sizes[1]}" ] && [ "${sizes[1]}" -lt "${sizes[2]}" ] || { echo "knowns: FAILED: the loop of $name is not written out"; failed=1; }
done
[ $failed = 0 ] && echo "knowns: ok" || { echo "knowns: FAILED"; exit 1; }
