#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# stripes.sh <soft.dylib> [<seed, 1> [<how many, 3> [<steps, 150>]]]: the caches of a program's memory are written out for the lines that a pass's tiles load and store, and no others (tools/stripes.m): every byte against an
# account, with the V3D in software, which does not see the processor's caches (V3DSOFTCACHES=1) and ends the program at the first line that nobody asked for. As it is; with a kext that knows no parts; with passes joined
# wherever it can be; with a kext that leaves out the groups of tiles without a draw; with rows that are owed; with tiles in two halves of the V3D's memory for them. A minute.
#   stripes.sh planted <soft.dylib> [<words of a name>]    the plug-in with one mistake each, which this has to find (half a minute for each)
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
planted=""; [ "${1:-}" != planted ] || { planted=yes; shift; }
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/stripes.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work/programs"
xcrun clang -mmacosx-version-min=26.0 -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -Wno-format -framework Foundation -framework Metal -framework IOSurface tools/stripes.m -o "$work/stripes"
export V3DSOFTCACHES=1 V3DSTALE=5a V3DCACHE="${V3DCACHE:-$work/programs}"
one() { # <name> <seed> <steps> <setting>... (perl is the system's, which loses DYLD_INSERT_LIBRARIES: so it is set in there)
    local name="$1" seed="$2" steps="$3" code=0; shift 3
    env V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" "$@" perl -e '$ENV{DYLD_INSERT_LIBRARIES} = shift; alarm 600; exec @ARGV' "$soft" "$work/stripes" "$seed" "$steps" \
        > "$work/$name-$seed.txt" 2> "$work/$name-$seed.log" || code=$?
    [ -n "$planted" ] || [ $code = 0 ] || { grep -h "WRONG\|FAILED" "$work/$name-$seed.txt" || true; grep -h "THE CACHES" "$work/$name-$seed.log" || true; } | cut -c1-300 | head -5
    [ -n "$planted" ] || echo "$name, seed $seed: exit $code: $(tail -1 "$work/$name-$seed.txt" | cut -c1-160)"
    [ $code = 0 ] || touch "$work/bad"
}
forced="V3DCOPIED=2 V3DJOINED=1 V3DWAITS=3"
if [ -n "$planted" ]; then
    only="${2:-}"; missed=0
    plant() { # <name> <file> <what is there> <what is there instead>
        case "$1" in *"$only"*) ;; *) return;; esac
        rm -rf "$work/source" "$work/v.bundle"; cp -R BroadcomV3D71MTLDriver "$work/source"; cp -R build/BroadcomV3D71MTLDriver.bundle "$work/v.bundle"
        python3 -I - "$work/source/BroadcomV3D71$2" "$3" "$4" <<'P' || { echo "$1: FAILED: there is no such place any more"; missed=1; return; }
import sys
path, old, new = sys.argv[1:]; text = open(path).read()
if text.count(old) != 1: sys.exit(1)
open(path, "w").write(text.replace(old, new))
P
        xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface \
            -IBroadcomV3D71 -I"$work/source/mesa" -Icompiler -o "$work/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$work"/source/*.m "$work"/source/*.c || { echo "$1: FAILED: it does not build"; missed=1; return; }
        codesign -f -s - "$work/v.bundle" 2> /dev/null
        export V3DBUNDLE="$work/v.bundle"; rm -f "$work/bad" "$work"/[abc]-*.txt "$work"/[abc]-*.log
        one a 1 60 X=1 & one b 2 60 $forced & one c 3 60 V3DSOFTSKIPS=1 & wait
        [ -e "$work/bad" ] && echo "$1: seen: $(cat "$work"/[abc]-*.txt "$work"/[abc]-*.log | grep -m1 "WRONG\|FAILED\|THE CACHES" | cut -c1-200)" || { echo "$1: FAILED: nobody saw it"; missed=1; }
    }
    plant "a row too few above" RenderPass.m "rows->first = MIN(rows->first, y * groupY);" "rows->first = MIN(rows->first, y * groupY + 1);"
    plant "a row too few below" RenderPass.m "rows->end = MAX(rows->end, (y + 1) * groupY);" "rows->end = MAX(rows->end, (y + 1) * groupY - 1);"
    plant "where a picture begins in its memory is forgotten" RenderPass.m "        lines->first = MIN(lines->first, picture->address + rows.first * picture->rowBytes);
        lines->end = MAX(lines->end, picture->address + end * picture->rowBytes);" "        lines->first = MIN(lines->first, memory.gpuAddress + rows.first * picture->rowBytes);
        lines->end = MAX(lines->end, memory.gpuAddress + end * picture->rowBytes);"
    plant "of two passes that are one job the rows of the first alone" RenderPass.m "    struct Bytes lines = {UINT64_MAX, 0};" "    struct Bytes lines = {UINT64_MAX, 0};
    const struct TileRows its = _rows;
    _rows = _foundIn.count > 1 ? ((BroadcomV3D71Job *)_foundIn.firstObject)->_rows : _rows;
    (void)its;"
    plant "nothing is written out after the job" RenderPass.m "            [self syncs:texture written:YES]; // never left out" "            // never left out"
    plant "nothing is written out before the job" RenderPass.m "            [self syncs:texture written:YES];
        }
        for (BroadcomV3D71Buffer *buffer in _stored) {" "        }
        for (BroadcomV3D71Buffer *buffer in _stored) {"
    plant "a picture that is loaded and not stored counts for nothing" RenderPass.m "                [self syncs:kept written:NO]; // drawn over, and not stored" ""
    plant "of two pictures in one memory the first alone" RenderPass.m "        lines->first = MIN(lines->first, picture->address + rows.first * picture->rowBytes);" "        if (lines->end != 0) { return YES; }
        lines->first = MIN(lines->first, picture->address + rows.first * picture->rowBytes);"
    plant "all of the memory is written out as before" RenderPass.m "    known && lines.first < lines.end ?" "    !known && lines.first < lines.end ?"
    exit $missed
fi
first="${2:-1}" many="${3:-3}" steps="${4:-150}"
for ((seed = first; seed < first + many; seed++)); do
    one plain $seed $steps X=1 & one whole $seed $steps V3DSOFTPARTS=0 STRIPESALL=1 & one joined $seed $steps $forced & wait
    one skips $seed $steps V3DSOFTSKIPS=1 $forced & one owed $seed $steps V3DROWS=2 V3DSTRAIGHT=2 & one alone $seed $steps V3DROWS=0 V3DSTRAIGHT=0 V3DCOPIED=0 V3DJOINED=0 V3DWAITS=0 V3DHIDDEN=0 &
    one halved $seed $steps V3DHALVES=2 & wait
done
[ ! -e "$work/bad" ] && echo "stripes: ok, $many seeds seven ways" || { echo "stripes: FAILED"; exit 1; }
