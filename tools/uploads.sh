#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# uploads.sh <soft.dylib>: pictures that the program or a kernel puts into textures, and passes that sample them (tools/uploads.m), by the plug-in in build/ with the V3D in software: as it comes, and with rows full of
# 0xee until somebody asks for them (V3DROWS=2). KEEP=<folder>: what came out stays there.
#   uploads.sh planted <soft.dylib>    the plug-in with one mistake each, which this has to find; it builds the program itself
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
planted=""; [ "${1:-}" != planted ] || { planted=yes; shift; }
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/uploads.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work"; work="$(cd "$work" && pwd)"
xcrun metal -mmacosx-version-min=26.0 -o "$work/uploads.metallib" tools/uploads.metal
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O2 -g -fobjc-arc -fmodules -Wall -Wextra -Werror -Wno-unused-parameter -framework Foundation -framework Metal -framework IOSurface tools/uploads.m "$soft" -o "$work/uploads" 2>&1 \
    | { grep -v "built for newer" || true; }
way() { # <bundle> <V3DROWS> <log>: 0 if it went well, on our device, and no job failed
    local code=0
    env V3DBUNDLE="$1" V3DROWS="$2" V3DCACHE= V3DSTALE=5a perl -e 'alarm 300; exec @ARGV' "$work/uploads" "$work/uploads.metallib" > "$3.txt" 2> "$3.log" || code=$?
    [ "$(tail -1 "$3.txt")" = "uploads: ok" ] && grep -q "^on Broadcom" "$3.txt" && grep -q "^soft: [1-9][0-9]* jobs, 0 failed" "$3.log" || code=$((code == 0 ? 1 : code))
    return $code
}
if [ -z "$planted" ]; then
    bad=0
    for rows in 1 2; do way "${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" $rows "$work/rows$rows" || bad=1; echo "== V3DROWS=$rows"; cut -c1-250 "$work/rows$rows.txt"; done
    [ $bad = 0 ] && echo "uploads: ok, two ways" || { echo "uploads: FAILED"; exit 1; }
    exit 0
fi
export SDK="$(xcrun --sdk macosx --show-sdk-path)" OBJECTS="$work/objects"; mkdir -p "$OBJECTS"
compiles() { xcrun clang -isysroot "$SDK" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -IBroadcomV3D71MTLDriver/mesa -Icompiler -c -o "$2" "$1"; }
export -f compiles; ls BroadcomV3D71MTLDriver/*.m BroadcomV3D71MTLDriver/*.c | xargs -P 3 -I{} bash -c 'compiles "$1" "$OBJECTS/$(basename "$1").o"' _ {}
missed=0
plant() { # <name> <what it has to say> <what is there in the passes' source> <what is there instead>
    local own="$work/$(tr -c 'a-zA-Z0-9\n' - <<< "$1")" file=BroadcomV3D71RenderPass.m; mkdir -p "$own"; cp -R build/BroadcomV3D71MTLDriver.bundle "$own/v.bundle"
    python3 -I - "BroadcomV3D71MTLDriver/$file" "$own/$file" "$3" "$4" <<'P' || { echo "$1: FAILED: there is no such place any more"; missed=1; return 0; }
import sys
path, to, old, new = sys.argv[1:]; text = open(path).read()
if text.count(old) != 1: sys.exit(1)
open(to, "w").write(text.replace(old, new))
P
    cp -R "$OBJECTS" "$own/objects"
    compiles "$own/$file" "$own/objects/$file.o" && xcrun clang -isysroot "$SDK" -mmacosx-version-min=26.5 -arch arm64 -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface \
        -o "$own/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$own"/objects/*.o && codesign -f -s - "$own/v.bundle" 2> /dev/null || { echo "$1: FAILED: it is not built"; missed=1; return 0; }
    if way "$own/v.bundle" 2 "$own/log"; then echo "$1: FAILED: nobody saw it"; missed=1
    elif grep -qE "FAILED: .*($2)" "$own/log.txt"; then echo "$1: seen: $(grep -m 1 -E "FAILED: .*($2)" "$own/log.txt" | cut -c1-200)"
    else echo "$1: FAILED: it ended otherwise: $(tail -1 "$own/log.txt" | cut -c1-200)"; missed=1; fi
    rm -rf "$own/v.bundle" "$own/objects"
}
plant "rows are brought for lookups too" "four pictures of a film" "    if (self.attachments == nil || _sampled == nil || [_sampled indexOfObjectIdenticalTo:texture] == NSNotFound) {" "    if (YES) {"
plant "what is drawn into and sampled gets no rows" "not stored, and sampled too" "        if (target == texture || target.copyForSampling == texture.copyForSampling || target.memory == texture.memory) {" "        if (NO) {"
plant "what is drawn into gets no rows" "what is loaded and not stored" "![self onlyLooksInto:kept of:targets]) {" "NO) {"
[ $missed = 0 ] && echo "uploads: ok: each planted mistake is seen" || { echo "uploads: FAILED"; exit 1; }
