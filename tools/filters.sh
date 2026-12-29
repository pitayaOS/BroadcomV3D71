#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
#
# filters.sh <soft.dylib>: kernels that go down or along the lines of a picture (tools/filters.metal) by our plug-in on the V3D in software, with joined lookups (the default;
# V3DC_ROWS_AS_WRITTEN takes them away) and without, in general and for known arguments, for both chips: the same results as this Mac's GPU, and those called fewer_... have fewer.
#
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# = 1 ] || { sed -n '6,7p' "$0"; exit 2; }
work=build/filters soft="$1"; mkdir -p "$work"
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/filters.metallib" tools/filters.metal
xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -framework Foundation -framework Metal tools/filters.m -o "$work/filters"
"$work/filters" "$work/filters.metallib" > "$work/here.txt"
default=1055351; [ -z "${V3DKNOWNNOW+set}" ] || unset V3DKNOWNNOW
one() { # <kernel> <patch> <allowed> <known: 0|1>
    local d="$work/$1.$2.$3.$4"; mkdir -p "$d"
    [ "$4" = 0 ] || export V3DKNOWNNOW=
    export V3DALLOW="$3" V3DPATCH="$2" V3DLOG=1 V3DCACHE= V3DBUNDLE="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}" ONLY="$1"
    DYLD_INSERT_LIBRARIES="$soft" "$work/filters" "$work/filters.metallib" > "$d/said.txt" 2> "$d/log.txt" || true
    grep "^$1 " "$work/here.txt" > "$d/here.txt" || true
    diff "$d/here.txt" "$d/said.txt" > "$d/diff.txt" || { echo "filters: FAILED: $1, patch $2, allowed $3, known $4: other results than this Mac's GPU: $(head -2 "$d/diff.txt" | tr '\n' ' ')"; return; }
    [ "$2" = 10 ] || return 0
    WAY=2 V3DBASE=0x1000 V3DLISTS="$d" DYLD_INSERT_LIBRARIES="$soft" "$work/filters" "$work/filters.metallib" > /dev/null 2>&1 || true
    QPURUN_STEPS=1 build/qpu-run sim. "$d/compute-000.txt" 2>&1 | sed -nE 's/.*threads of [0-9]+ ([0-9.]+) instructions and ([0-9.]+) lookups.*/\1 \2/p' > "$d/count.txt"
}
export work soft; export -f one
names=(); while IFS= read -r name; do names+=("$name"); done < <(cut -d' ' -f1 "$work/here.txt" | uniq)
for k in "${names[@]}"; do for chip in 10 7; do for known in 0 1; do for allow in $default $((default | 1 << 24)); do echo "$k $chip $allow $known"; done; done; done; done \
    | xargs -P 4 -L 1 bash -c 'one "$@"' one > "$work/failed.txt"
for k in "${names[@]}"; do for known in 0 1; do
    read -r shorter fewer < "$work/$k.10.$default.$known/count.txt" || { echo "filters: FAILED: $k was not counted" >> "$work/failed.txt"; continue; }
    read -r longer more < "$work/$k.10.$((default | 1 << 24)).$known/count.txt" || continue
    printf '%-24s known %s: %7s instructions and %5s lookups, joined %7s and %5s\n' "$k" "$known" "$longer" "$more" "$shorter" "$fewer"
    # (that no thread comes to an edge only the known size of the grid says)
    case "$k $known" in "fewer_down_edges 0") ;; fewer_*) awk -v a="$fewer" -v b="$more" 'BEGIN { exit !(a * 1.1 < b) }' || echo "filters: FAILED: $k, known $known: $fewer lookups, and $more one by one" >> "$work/failed.txt" ;;
        same_*) [ "$fewer" = "$more" ] || echo "filters: FAILED: $k, known $known: $fewer lookups in place of $more" >> "$work/failed.txt" ;; esac
done; done > "$work/counts.txt"
cut -c1-260 "$work/failed.txt"
[ ! -s "$work/failed.txt" ] && [ "${#names[@]}" = 43 ] && echo "filters: ok, ${#names[@]} kernels, 16 shapes" || { echo "filters: FAILED"; exit 1; }
