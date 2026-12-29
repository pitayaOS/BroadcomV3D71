#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# readers.sh <soft.dylib> [<seed, 1> [<how many, 30>]]: whoever reads what passes draw that are drawn as one, early, or without their copy for sampling (BroadcomV3D71Together.h), by the plug-in on the V3D in software:
# three command buffers at a time, encoded side by side or one after the other, with textures, functions and commands of all kinds (tools/readers.m), and cases with one trap each. Each pass for itself
# (V3DCOPIED=0 V3DJOINED=0), drawn together wherever it can be, and as it is without any variable: the same pictures bit for bit, for the processor and for the GPU. Then with another thread that reads
# all the time, which may not change what comes of it. (tools/once.sh has mistakes that are planted, and jobs that fail)
# V3DSTALE=5a: memory that is used again is full of that. V3DCOVERED=2: small passes too look at what they cover. V3DSOFTSKIPS=1: the kext's own choice of tiles.
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; seed="${2:-1}"; count="${3:-30}"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/readers.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work/programs"
xcrun metal -mmacosx-version-min=26.0 -o "$work/readers.metallib" tools/readers.metal
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -framework Foundation -framework Metal -framework IOSurface tools/readers.m "$soft" -o "$work/readers" 2>&1 \
    | { grep -v "built for newer" || true; }
export V3DSTALE=5a V3DCOVERED=2 V3DSOFTSKIPS=1 V3DCACHE="${V3DCACHE:-$work/programs}" V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}"; failed=0
run() { # <name> <what readers is to do>...
    local name="$1"; shift
    perl -e 'alarm 560; exec @ARGV' "$work/readers" "$work/readers.metallib" "$work/$name" "$@" > "$work/$name.txt" 2>&1 || { echo "readers: $name: FAILED: $(tail -1 "$work/$name.txt")"; failed=1; }
}
same() {
    cmp -s "$work/$1" "$work/$2" || { echo "readers: $2: WRONG: other pictures than one after the other: $({ diff "$work/$1" "$work/$2" || true; } | sed -n 's/^> *\([^:]*\):.*/\1/p' | head -12 | tr '\n' ' ')"; failed=1; }
}
for what in cases "random $seed $count"; do
    n="${what%% *}"; read -r -a words <<< "$what"
    V3DCOPIED=0 V3DJOINED=0 run "$n-apart" "${words[@]}"
    V3DCOPIED=2 V3DWAITS=3 run "$n-together" "${words[@]}"; same "$n-apart" "$n-together"
    run "$n-plain" "${words[@]}"; same "$n-apart" "$n-plain"
done
grep '^readers: .* groups;' "$work/random-together.txt" || failed=1
# (V3DSTRAIGHT=0: what the processor wrote is in the rows at once; else another texture over the same memory may be read without it, with each pass for itself too)
READERSBESIDE=1 V3DSTRAIGHT=0 V3DCOPIED=2 V3DWAITS=3 run random-beside random "$seed" "$count"; same random-apart random-beside
# So large that it costs more to store the copy than to make some of it right; and that the GPU draws several tiles at a time
export READERSSIZE=1100x1040 READERSROUNDS=2
V3DCOPIED=0 V3DJOINED=0 run large-apart cases storedcorners; V3DCOPIED=2 run large-together cases storedcorners; same large-apart large-together
export READERSROUNDS=1
V3DCOPIED=0 V3DJOINED=0 run thread-apart cases thread; V3DCOPIED=2 run thread-together cases thread; same thread-apart thread-together
[ $failed = 0 ] && echo "readers: ok: whoever reads sees the same pictures, however the passes are drawn" || exit 1
