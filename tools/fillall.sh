#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# fillall.sh [<steps>]...: steps of tools/series.sh with EVERY surface copied for sampling by the GPU, however small. V3DFILL=2 alone does not do that: for less than some 12 areas of 64 x 64 the processor is
# sooner done, and BroadcomV3D71MakesByGPU() leaves them to it, which is most of what the tests have. Here the plug-in is built without that question, in a copy of the project; the driver itself stays as it is.
# Each argument is a list of steps, one after the other; the lists run side by side, each in a copy of its own. A line for each step as it ends. KEEP=<folder>: the copies and the logs stay there.
# Without a list: those that have surfaces and a GPU that draws. (calls, early, inuse, space and textures have one that only pretends; pacering and notearly count jobs, of which there are more here.)
# formats takes this Mac's own GPU for what is right: beside an M1 samples-read-92 and between-152 are others with any plug-in, also with V3DFILL=0 (an M4 Max has all of them as the V3D).
# ANYFAILS=1: tools/once.sh lets some jobs fail by their numbers, which are others here. Needs what build-plugin.sh needs. The limits of time in the steps are four times as long here, as the lists share the machine.
set -uo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/fillall.XXXXXX")}"; mkdir -p "$work/logs"; work="$(cd "$work" && pwd)"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT
unset KEEP # (which is a folder for each step, too: all of them would write into this one, beside each other)
lists=("$@"); [ $# -gt 0 ] || lists=("copies reuse short inrows midway behind dropped moves hidden" "fillformats readers recorded regions filmpaths formats unseen" "once")
first="$work/1"
if [ ! -e "$first/built" ]; then
    rm -rf "$first"; mkdir -p "$first/build"
    for one in *; do [ "$one" = build ] || cp -Rc "$one" "$first/" || exit 1; done
    for one in llvm mesa compiler airc library; do [ ! -e "build/$one" ] || ln -s "$root/build/$one" "$first/build/$one"; done
    python3 -I - "$first/BroadcomV3D71MTLDriver/BroadcomV3D71Together.m" <<'P' || { echo "fillall: FAILED: the question of what takes less is no longer where it was"; exit 1; }
import sys
text = open(sys.argv[1]).read(); old = "if (count * kBringCell <= kJob || byGPU(cells, processor) >= processor || restsNow(texture)) {"
if text.count(old) != 1: sys.exit(1)
open(sys.argv[1], "w").write(text.replace(old, "if (count == 0 || restsNow(texture)) {"))
P
    sed -i '' -E 's/alarm ([0-9]{2,});/alarm 4 * \1;/g' "$first"/tools/*.sh
    (cd "$first" && bash tools/build-plugin.sh) > "$work/logs/build.txt" 2>&1 || { echo "fillall: FAILED: the plug-in is not built: $(grep -m 1 error: "$work/logs/build.txt" | cut -c1-200)"; exit 1; }
    touch "$first/built"
fi
k=0; for list in "${lists[@]}"; do k=$((k + 1)); [ "$k" = 1 ] || [ -e "$work/$k/built" ] || cp -Rc "$first" "$work/$k" || exit 1; done
rm -f "$work/failed"; k=0
for list in "${lists[@]}"; do
    k=$((k + 1))
    (
        cd "$work/$k" || exit 1; read -ra steps <<< "$list"
        for name in ${steps[@]+"${steps[@]}"}; do
            began=$SECONDS; to="$work/logs/$name"
            V3DFILL=2 ANYFAILS="${ANYFAILS:-1}" OLD=1 BOUNDED_SAY=1 ONLY="$name" bash tools/series.sh "$to" > "$to.txt" 2>&1; code=$?
            echo "fillall: $(grep "^$name: exit" "$to.txt" || tail -1 "$to.txt" | cut -c1-200), $((SECONDS - began)) s"
            if [ $code != 0 ]; then # what it says of its failures, and its own logs, if they are not large
                echo "$name" >> "$work/failed"; grep -hE "WRONG|FAILED|exit [1-9]" "$to/$name.txt" | cut -c1-300 | head -8 | sed "s/^/    $name: /"
                mkdir -p "$to/kept"; (cd "$to/tmp" && find . -type f \( -name '*.txt' -o -name '*.log' -o -name said -o -name notes \) -size -1000k -print0 | xargs -0 tar cf - 2>/dev/null) | tar xf - -C "$to/kept" 2>/dev/null
            fi
            rm -rf "$to/tmp"
        done
    ) &
done
wait
[ ! -e "$work/failed" ] && echo "fillall: ok: every step" || { echo "fillall: FAILED: $(tr '\n' ' ' < "$work/failed")"; exit 1; }
