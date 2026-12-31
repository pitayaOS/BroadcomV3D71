#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# hiddenlists.sh <soft.dylib> [<seed, 11> [<how many, 40>]]: the binner's lists of draws that are left out or cut (BroadcomV3D71Hidden.h), command by command. The cases and random command buffers of tools/hidden.m and the
# made-up picture of tools/recorded.py, each with V3DHIDDEN=0 and with 2 or as the driver decides, passes for themselves and as one, as a 7.1.10 and a 7.1.7:
#   tools/hiddenlists.py   every draw that is left has all the state that it had with every draw drawn, and the windows of one that is cut have nothing in common; the renderer's list is the same
#   tools/joined.py        nothing is left over from the pass before; no window past the frame
#   tools/hiddenpaints.py  what the V3D in software painted less, beside what the driver says of it
# ONLY=<a part of a name>, as 10-cases-together. PATCHES=10. KEEP=<folder>: the lists stay there.
#   hiddenlists.sh planted <soft.dylib>    the plug-in with a mistake in how it changes the lists, each of which tools/hiddenlists.py has to find
# V3DSOFTCLOCK: slow, so that the two are joined alike
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
if [ "${1:-}" = planted ]; then
    work="$(mktemp -d "${TMPDIR:-/tmp}/planted.XXXXXX")"; trap 'rm -rf "$work"' EXIT; missed=0
    plant() { # <name> <what is there> <what is there instead>
        rm -rf "$work/source" "$work/v.bundle"; cp -R BroadcomV3D71MTLDriver "$work/source"; cp -R build/BroadcomV3D71MTLDriver.bundle "$work/v.bundle"
        python3 -I -c 'import sys; p, a, b = sys.argv[1:]; s = open(p).read(); assert s.count(a) == 1; open(p, "w").write(s.replace(a, b))' "$work/source/BroadcomV3D71RenderPass.m" "$2" "$3" || { echo "$1: FAILED: there is no such place any more"; missed=1; return; }
        xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface \
            -IBroadcomV3D71 -I"$work/source/mesa" -Icompiler -o "$work/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$work"/source/*.m "$work"/source/*.c
        codesign -f -s - "$work/v.bundle" 2> /dev/null
        if V3DBUNDLE="$work/v.bundle" PATCHES=10 ONLY=cases-together bash tools/hiddenlists.sh "$soft" > "$work/said.txt" 2>&1; then echo "$1: FAILED: nobody saw it"; missed=1; else echo "$1: seen: $(grep -m 2 'job-.*: ' "$work/said.txt" | sed 's/.*job-/job-/' | cut -c1-260 | tr '\n' ';')"; fi
    }
    soft="$2"
    plant "the window stays the last side's" "            putClip(&l, hid->window);" ""
    plant "the first vertex stays for the next draw" "        if (put->vertices != NULL) {
            memcpy(put->vertices, nothing, sizeof(hid->vertices));" "        if (NO) {
            memcpy(put->vertices, nothing, sizeof(hid->vertices));"
    plant "the programs go with a draw whose next has the same" "            names->keepsNames = YES;" ""
    plant "the way back is a command too far" ".address = put->after);" ".address = put->after + V3D71_CLIP_WINDOW_length);"
    exit $missed
fi
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; seed="${2:-11}"; count="${3:-40}"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/hiddenlists.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work/programs"; failed=0
for t in hidden recorded; do
    xcrun metal -mmacosx-version-min=26.0 -o "$work/$t.metallib" "tools/$t.metal"
    xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -g -fobjc-arc -fmodules -w -framework Foundation -framework Metal -framework IOSurface "tools/$t.m" "$soft" -o "$work/$t" 2> /dev/null
done
python3 -I tools/recorded.py scenes 1 > "$work/scenes.txt"
export V3DCACHE="${V3DCACHE:-$work/programs}" V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" V3DSTALE=5a V3DSOFTSKIPS=1 V3DSOFTCLOCK=1000 V3DSOFTPAINTS=1 V3DTOGETHER=1
run() { # <name> <V3DHIDDEN> <program> <argument>...
    local name="$1" how="$2"; shift 2; mkdir -p "$work/$name"
    V3DHIDDEN=$how V3DLISTS="$work/$name" "$@" > "$work/$name.txt" 2> "$work/$name.log" || { echo "$name: FAILED: $(tail -1 "$work/$name.log")"; failed=1; }
}
two() { # <name> <V3DHIDDEN> <program> <argument>...
    local name="$1" how="$2"; shift 2; case "$name" in *"${ONLY:-}"*) ;; *) return 0;; esac; run "$name-all" 0 "$@"; run "$name-hidden" "$how" "$@"
    echo "== $name"; python3 -B tools/hiddenlists.py "$work/$name-all" "$work/$name-hidden" > "$work/said.txt" || failed=1
    tail -12 "$work/said.txt"; ! grep -q ' 0 of them with hidden draws' "$work/said.txt" || { echo "$name: FAILED: nothing is hidden"; failed=1; }
    python3 -B tools/joined.py "$work/$name-hidden" | tail -4 || { [ "${name%-apart}" != "$name" ] || failed=1; } # (without joined passes it has nothing to say)
    python3 -B tools/hiddenpaints.py "$work/$name-all.log" "$work/$name-hidden.log" | tail -1
}
for patch in ${PATCHES:-10 7}; do
    export V3DPATCH=$patch
    for what in cases "random $seed $count"; do
        read -r -a words <<< "$what"; it=("$work/hidden" "$work/hidden.metallib" "$work/out" "${words[@]}")
        export V3DCOVERED=2; export V3DCOPIED=0 V3DJOINED=0; two "$patch-${words[0]}-apart" 2 "${it[@]}"
        export V3DCOPIED=2 V3DJOINED=1 V3DWAITS=3; two "$patch-${words[0]}-together" 2 "${it[@]}"; two "$patch-${words[0]}-decided" 1 "${it[@]}"; unset V3DCOVERED V3DWAITS
    done
    # (V3DCOVERED=2: the picture is small, and few of its vertices would be looked at)
    export V3DCOVERED=2 V3DCOPIED=2 V3DJOINED=1 V3DWAITS=3; two "$patch-picture" 1 "$work/recorded" "$work/recorded.metallib" "$work/scenes.txt" 2; unset V3DCOVERED V3DWAITS
done
[ $failed = 0 ] && echo "hiddenlists: ok" || { echo "hiddenlists: FAILED"; exit 1; }
