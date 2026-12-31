#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# browser.sh <soft.dylib> [<seed, 11> [<how many, 60>]]: a browser's window under a film, at its real size (tools/browser.m), with the V3D in software: every pixel against what was written, and how many copies and jobs
# each picture took. Some ways side by side: as it comes, with passes together wherever they can be, and each for itself; then surfaces of 1 MiB and more at random in the same ways, with the processor's caches apart from
# what the GPU reads, and with copies given back after each job (V3DGIVEBACKAT=2). WAYS="steps-plain random-together": these alone. KEEP=<folder>: what came out stays there.
# Software shows no times, but for V3DSOFTCLOCK: the driver is told a thousandth of what this V3D takes, or it would join no passes as they take too long.
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; seed="${2:-11}"; many="${3:-60}"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/browser.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work/programs"; failed=0; names=()
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O2 -g -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -framework Foundation -framework Metal -framework IOSurface tools/browser.m -o "$work/browser"
export V3DPATCH="${V3DPATCH:-10}" V3DCACHE="${V3DCACHE:-$work/programs}" V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" V3DSTALE=5a V3DSOFTSKIPS=1 V3DSOFTCLOCK=1000
together=(BROWSERWAY=together V3DHIDDEN=2 V3DCOVERED=2 V3DCOPIED=2 V3DWAITS=3); apart=(BROWSERWAY=apart V3DHIDDEN=2 V3DCOVERED=2 V3DCOPIED=0 V3DJOINED=0)
way() { # <name> <setting>... -- <what browser is to do>... (perl is the system's, which loses DYLD_INSERT_LIBRARIES: so it is set in there)
    local name="$1" with=(); shift
    while [ "$1" != -- ]; do with+=("$1"); shift; done; shift
    [ -z "${WAYS:-}" ] || [[ " $WAYS " == *" $name "* ]] || return 0
    { code=0; env "${with[@]}" perl -e '$ENV{DYLD_INSERT_LIBRARIES} = shift; alarm 1500; exec @ARGV' "$soft" "$work/browser" "$@" > "$work/$name.txt" 2> "$work/$name.log" || code=$?; echo $code > "$work/$name.code"; } &
    names+=("$name"); [ $((${#names[@]} % 4)) != 0 ] || wait # (four at a time)
}
way steps-plain X=1 -- steps; way steps-together "${together[@]}" -- steps; way steps-apart "${apart[@]}" -- steps
way random-plain X=1 -- random "$seed" "$many"; way random-together "${together[@]}" -- random "$seed" "$many"; way random-apart "${apart[@]}" -- random "$seed" "$many"
way random-caches "${together[@]}" V3DSOFTCACHES=1 V3DSOFTAGAIN=1 -- random "$((seed + 1))" "$many"; way random-givenback BROWSERLOOSE=1 BROWSERWAY=together V3DHIDDEN=2 V3DCOVERED=2 V3DCOPIED=2 V3DWAITS=3 V3DGIVEBACKAT=2 -- random "$((seed + 2))" "$many"
wait
for name in ${names[@]+"${names[@]}"}; do
    code="$(cat "$work/$name.code")"; jobs="$(grep '^soft: .* jobs, ' "$work/$name.log" | tail -1 || true)"
    if [ $code = 0 ] && [[ "$jobs" == *" 0 failed" ]]; then echo "$name: $(grep -v '^browser: ok' "$work/$name.txt" | grep '^browser: random' | cut -c10- || true) $(tail -1 "$work/$name.txt")"
    else failed=1; echo "$name: FAILED: exit $code, ${jobs:-no line of the V3D in software}: $(tail -1 "$work/$name.txt")"; grep WRONG "$work/$name.txt" | cut -c1-260 | head -8 || true; fi
done
[ $failed = 0 ] && echo "browser: ok" || { echo "browser: FAILED"; exit 1; }
