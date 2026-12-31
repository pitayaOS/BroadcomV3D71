#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# unseen.sh <soft.dylib> cases [<name>...] | random <seed> <how many> [quads]: whether anybody can tell that draws were left out, or drawn around what covers them (tools/unseen.m says how, and in what it is
# another test than tools/hidden.sh). By the plug-in on the V3D in software, each way with V3DHIDDEN=0 and with V3DHIDDEN=2 and nothing else that differs: passes apart, together wherever it can be, and as it is
# without any variable. WAYS="together": these alone. PATCH=7: as a V3D 7.1.7. KEEP=<folder>: what came out stays there. Beside the ways of a setting: MORE="V3DSOFTCACHES=1 ..."
# Before windows ended between squares of 2 x 2 pixels it found functions that go by the others of their square: cases square-... and alone-helped, and random ... quads. The V3D in software gives a helper nothing
# of the tile. One whose helpers find what is there (in softgpu.c `b->on[l] ? s_tile.colour[n][spot[l]][q][k] : 0` without its condition) also finds a reader beside what is hidden: cases window-... (No case of
# its own any more for functions that ask for their group, as quad_sum does: they are drawn whole.)
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; shift
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/unseen.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work/programs"; failed=0
xcrun metal -mmacosx-version-min=26.0 -o "$work/unseen.metallib" tools/unseen.metal
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -framework Foundation -framework Metal -framework IOSurface tools/unseen.m "$soft" -o "$work/unseen" 2>&1 \
    | { grep -v "built for newer" || true; }
export V3DCACHE="${V3DCACHE:-$work/programs}" V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" V3DSTALE=5a V3DCOVERED=2 V3DSOFTSKIPS=1 V3DPATCH="${PATCH:-10}"
more=(); [ -z "${MORE:-}" ] || read -r -a more <<< "$MORE"
for way in ${WAYS:-apart together plain}; do
    case "$way" in apart) set_=(V3DCOPIED=0 V3DJOINED=0);; together) set_=(V3DCOPIED=2 V3DWAITS=3);; plain) set_=(V3DPLAIN=1);; esac
    for hidden in 0 2; do
        env "${set_[@]}" ${more[@]+"${more[@]}"} V3DHIDDEN=$hidden "$work/unseen" "$work/unseen.metallib" "$work/$way-$hidden" "$@" > "$work/$way-$hidden.txt" 2>&1 || { echo "unseen: $way, V3DHIDDEN=$hidden: FAILED: $(tail -1 "$work/$way-$hidden.txt")"; failed=1; }
    done
    echo "unseen: $way: $(grep -c . "$work/$way-2") command buffers, $(grep -c ' ERROR;' "$work/$way-2" || true) with an error; $(grep '^unseen: .* command buffers:' "$work/$way-2.txt" | cut -d: -f3 || true)"
    python3 -I - "$work/$way-0" "$work/$way-2" "$way" <<'END' || failed=1
import sys
a, b = ([line.rstrip("\n") for line in open(p)] for p in sys.argv[1:3]); wrong = 0; lost = False
if len(a) != len(b): print(f"unseen: {sys.argv[3]}: FAILED: {len(a)} and {len(b)} lines"); sys.exit(1)
for one, two in zip(a, b):
    name = one.split(":")[0]
    lost = lost and not (name.isdigit() and int(name) % 4 == 0) and name.isdigit() # (each fourth begins with all pictures anew)
    lost |= " ERROR;" in one or " ERROR;" in two # what is in the pictures after a command buffer that failed, Metal does not say
    if one != two and not lost:
        wrong += 1; other = [y.split("=")[0] for x, y in zip(one.split(";")[0].split(), two.split(";")[0].split()) if x != y]
        if wrong <= 12: print(f"unseen: {sys.argv[3]}: WRONG: {two.split(':')[0]}: {' '.join(other)}")
if wrong: print(f"unseen: {sys.argv[3]}: {wrong} of {len(a)} are not the same"); sys.exit(1)
# what failed is not compared: that may be one now and then, and not most of them
errors = sum(" ERROR;" in one or " ERROR;" in two for one, two in zip(a, b))
if 10 * errors > len(a): print(f"unseen: {sys.argv[3]}: FAILED: {errors} of {len(a)} command buffers were not drawn"); sys.exit(1)
END
done
[ $failed = 0 ] && echo "unseen: ok" || exit 1
