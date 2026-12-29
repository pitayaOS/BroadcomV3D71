#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# softscenes.sh <group>...|all [<folder>]: the scenes of groups of tools/scenes.m (stages, ...) by this Mac's GPU and by the plug-in on the V3D in software, and whether their pictures are the
# same, as near as tools/linux-gpu.sh wants it of a Pi (tools/softscenes.py). It says which scenes that GPU does not draw: those need a Pi.
# A picture that differs is drawn once more with corners on 256ths of a pixel, as this Mac's GPU has them (V3DSOFTCORNERS=256): a V3D has them on 64ths, and a pixel that an edge passes by so little
# is no mistake. What differs even then has to be in tools/softscenes-known.txt, with its reason and how many elements it may be; what is there and does not differ has to go.
# all: every group but those that tools/softscenes-known.txt leaves out. This Mac's pictures stay in build/soft/scenes as long as the scenes do, so its GPU draws them once.
# FAILS if a picture differs and is not known. A last word with a / in it is the folder. Needs tools/build-plugin.sh. V3DBUNDLE: another plug-in.
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; out="$root/build/soft"; known=tools/softscenes-known.txt
[ $# -ge 1 ] || { sed -n 5,13p "$0"; exit 2; }
work=""; groups=(); for word in "$@"; do case "$word" in */*) work="$word" ;; all) while IFS= read -r g; do groups+=("$g"); done < <(sed -n '/groups\[\] = {/,/};/p' tools/scenes.m | grep -o '{"[a-z]*"' | tr -d '{"' | grep -vxF -f <(sed -n 's/^group \([a-z]*\):.*/\1/p' "$known")) ;; *) groups+=("$word") ;; esac; done
[ -n "$work" ] || { work="$(mktemp -d "${TMPDIR:-/tmp}/softscenes.XXXXXX")"; trap 'rm -rf "$work"' EXIT; }
for file in tools/soft/*.[mch] tools/soft/*.cpp tools/qpu-run.c tools/programs/pretend.m; do [ "$out/nets" -nt "$file" ] || { bash tools/soft/build.sh > /dev/null; break; }; done
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -Wno-deprecated-declarations -framework Foundation -framework Metal -framework IOSurface -IBroadcomV3D71 \
    tools/scenes.m "$out/soft.dylib" -o build/scenes-soft 2>&1 | { grep -v "built for newer" || true; }
export V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" V3DCACHE="${V3DCACHE:-}" mac="$out/scenes/$(cat tools/scenes.m tools/scenes.metal tools/stages.metal tools/linked.metal | shasum | cut -c1-12)"
one() { # <group>: its pictures by both, in $work/<group>
    local g="$1" w="$work/$1"; mkdir -p "$w/ours" "$w/finer" "$mac"
    if [ ! -e "$mac/$g/done" ]; then
        mkdir -p "$mac/$g"; V3DREAL=1 SCENES="$g" perl -e 'alarm 100; exec @ARGV' build/scenes-soft --system "$mac/$g" > "$mac/$g.txt" 2>&1 || { echo "$g: FAILED on this Mac's own GPU: $(grep -m 1 FAILED "$mac/$g.txt")"; return 1; }
        touch "$mac/$g/done"
    fi
    ln -sfn "$mac/$g" "$w/mac"
    SCENES="$g" perl -e 'alarm 400; exec @ARGV' build/scenes-soft --system "$w/ours" > "$w/ours.txt" 2>&1 || true
    python3 -I tools/softscenes.py "$w" tools/softscenes-known.txt > "$w/said.txt" || {
        V3DSOFTCORNERS=256 SCENES="$g" perl -e 'alarm 400; exec @ARGV' build/scenes-soft --system "$w/finer" > "$w/finer.txt" 2>&1 || true
        python3 -I tools/softscenes.py "$w" tools/softscenes-known.txt finer > "$w/said.txt" || true; }
    sed "s/^/$g: /" "$w/said.txt"
}
export -f one; export work out
printf '%s\0' "${groups[@]}" | xargs -0 -P "${CORES:-2}" -n 1 bash -c 'one "$0"' | tee "$work/all.txt" | grep -v ": [0-9]* pictures as this Mac's, .* 0 FAILED\$" || true
wrong="$(grep -c FAILED < <(grep -v " 0 FAILED\$" "$work/all.txt") || true)"; whole="$(grep -c " 0 FAILED\$" "$work/all.txt" || true)"
awk -v groups="$whole" -v of="${#groups[@]}" '/pictures as this Mac/ { for (i = 2; i <= NF; i++) if ($i == "pictures") same += $(i - 1); else if ($i == "corners,") corners += $(i - 1); else if ($i == "known,") known += $(i - 1); }
    END { printf "softscenes: %d of %d groups: %d pictures as this Mac'"'"'s, %d of them with its finer corners alone, %d otherwise for a known reason\n", groups, of, same, corners, known }' "$work/all.txt"
[ "$wrong" = 0 ] && [ "$whole" = "${#groups[@]}" ] || { echo "softscenes: FAILED: $((${#groups[@]} - whole)) groups"; exit 1; }
