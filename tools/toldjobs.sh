#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# toldjobs.sh <soft.dylib>: the files that a told picture writes with the word "jobs" (BroadcomV3D71Told.h), by the plug-in on the V3D in software with the made-up picture of tools/recorded.py:
#   pixels    no piece of any picture is in them, neither of what a pass samples nor of what it draws into; that a piece would be found is seen by the files of V3DLISTS, where they are
#   corners   tools/jobcorners.py finds the corners of all draws in them, as the lines say
#   room      too many files of ours lie there already: the oldest go, and what others put there stays, as do folders and links with names like ours, and where the links lead
#   none      less than 5 GB are free, or less than a twentieth of the disk: nothing is written, and a line says why. link: the same if the folder "told" is a link
#   old       ours of more than a week go with the first told picture, whatever was asked
# KEEP=<folder>: what came out stays there.
#   toldjobs.sh planted <soft.dylib> [<words of a name>]    the plug-in with one mistake each, which this has to find. PARTS=<n> PART=<0 to n - 1>: each n-th of them
set -euo pipefail; ulimit -f 4000000; cd "$(dirname "$0")/.."; root="$PWD"
if [ "${1:-}" = planted ]; then
    soft="${2:?the V3D in software}"; only="${3:-}"; work="$(mktemp -d "${TMPDIR:-/tmp}/planted.XXXXXX")"; trap 'rm -rf "$work"' EXIT; missed=0; turn=0; mkdir "$work/objects"
    bash tools/toldjobs.sh "$soft" > "$work/said.txt" 2>&1 || { echo "planted: FAILED: something is wrong without a mistake too: $(grep 'WRONG\|FAILED' "$work/said.txt" | head -2 | cut -c1-300)"; exit 1; }
    export WORK="$work" SDK="$(xcrun --sdk macosx --show-sdk-path)"
    compiles() { # <source> <object>
        xcrun clang -isysroot "$SDK" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -IBroadcomV3D71MTLDriver/mesa -Icompiler -c -o "$2" "$1"
    }
    export -f compiles; ls BroadcomV3D71MTLDriver/*.m BroadcomV3D71MTLDriver/*.c | xargs -P 4 -I{} bash -c 'compiles "$1" "$WORK/objects/$(basename "$1").o"' _ {}
    plant() { # <name> <file> <what is there> <what is there instead>
        case "$1" in *"$only"*) ;; *) return 0;; esac; turn=$((turn + 1)); [ $((turn % ${PARTS:-1})) = "${PART:-0}" ] || return 0
        rm -rf "$work/v.bundle" "$work/changed"; cp -R build/BroadcomV3D71MTLDriver.bundle "$work/v.bundle"; cp -R "$work/objects" "$work/changed"
        python3 -I - "BroadcomV3D71MTLDriver/BroadcomV3D71$2" "$work/BroadcomV3D71$2" "$3" "$4" <<'P' || { echo "$1: FAILED: there is no such place any more"; missed=1; return; }
import sys
from_, to, old, new = sys.argv[1:]; text = open(from_).read()
if text.count(old) != 1: sys.exit(1)
open(to, "w").write(text.replace(old, new))
P
        compiles "$work/BroadcomV3D71$2" "$work/changed/BroadcomV3D71$2.o" || { echo "$1: FAILED: it does not compile"; missed=1; return; }
        xcrun clang -isysroot "$SDK" -mmacosx-version-min=26.5 -arch arm64 -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface -o "$work/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$work"/changed/*.o
        codesign -f -s - "$work/v.bundle" 2> /dev/null
        if V3DBUNDLE="$work/v.bundle" bash tools/toldjobs.sh "$soft" > "$work/said.txt" 2>&1; then echo "$1: FAILED: nobody saw it"; missed=1; else echo "$1: seen: $(grep -m 1 WRONG "$work/said.txt" | cut -c1-230)"; fi
    }
    plant "what a pass draws into is written" RenderPass.m "} else if (_withoutPictures && [kept isKindOfClass:[BroadcomV3D71Memory class]] && [(BroadcomV3D71Memory *)kept hasPicture]) {" "} else if (NO) {"
    plant "a copy does not say that it has a picture" Texture.m "            own->_memory.hasPicture = YES;" ""
    plant "what a pass samples is written" RenderPass.m "            if (_withoutPictures) {
                continue;" "            if (NO) {
                continue;"
    plant "every name is ours" Compiler.m "    return isLike(name, \"picture-#-#-#.txt\") || " "    return YES || "
    plant "a folder and a link are files" Compiler.m " != 0 || !S_ISREG(is.st_mode) || is.st_uid != geteuid()
            || (is.st_mtimespec" " != 0
            || (is.st_mtimespec"
    plant "a link is what it leads to" Compiler.m "if (!isToldName(entry->d_name) || fstatat(dirfd(all), entry->d_name, &is, AT_SYMLINK_NOFOLLOW) != 0" "if (!isToldName(entry->d_name) || fstatat(dirfd(all), entry->d_name, &is, 0) != 0"
    plant "the folder may be a link" Compiler.m "lstat(folder.fileSystemRepresentation, &is) != 0" "stat(folder.fileSystemRepresentation, &is) != 0"
    plant "the newest go first" Compiler.m "for (size_t i = 0; i < count && bytes > most; i++) {" "for (size_t i = count; i-- > 0 && bytes > most;) {"
    plant "what is free is not asked" Compiler.m "    if (left - wanted < least) {" "    if (NO) {"
    plant "a twentieth of the disk does not count" Compiler.m "least = MAX(kLeastFree, all / kShareOfDisk)" "least = kLeastFree"
    plant "a twentieth of what is free does not count" Compiler.m "most = MIN(kMostTold, left / kShareOfDisk)" "most = kMostTold"
    plant "what is old stays" Told.m "        BroadcomV3D71TakeOldToldAway();" ""
    plant "a few hours are old" Compiler.m "kToldSeconds = 7 * 24 * 3600" "kToldSeconds = 1800"
    exit $missed
fi
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/toldjobs.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; failed=0
xcrun metal -mmacosx-version-min=26.0 -o "$work/recorded.metallib" tools/recorded.metal
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O2 -g -fobjc-arc -fmodules -Wall -Wextra -framework Foundation -framework Metal -framework IOSurface tools/recorded.m "$soft" -o "$work/recorded" 2>&1 | { grep -v "built for newer" || true; }
python3 -I tools/recorded.py scenes 1 > "$work/scenes.txt"
way() { # <name> <what is asked> <setting>...
    local name="$1" asked="$2"; shift 2; mkdir -p "$work/$name/kept"; echo "$asked" > "$work/$name/asked"
    env V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" V3DPERF=1 V3DLOG=1 V3DPATCH="${V3DPATCH:-10}" V3DCACHE="$work/$name/kept" V3DPICTURE="$work/$name/asked" WAITS=2 "$@" \
        perl -e 'alarm 200; exec @ARGV' "$work/recorded" "$work/recorded.metallib" "$work/scenes.txt" 2 > "$work/$name/said" 2> "$work/$name/log" || { echo "toldjobs: $name: FAILED: WRONG: $(tail -1 "$work/$name/log" | cut -c1-200)"; failed=1; }
}
is() { local said; said="$(python3 -I tools/toldjobs.py is "$work/$1/kept/told" "$work/$1/outside" "$2" "$work/$1/log")" || failed=1; echo "$said" | sed "s/^/$1: /"; }
wide=1000000000000,2000000000000; mkdir -p "$work/pixels/lists"
way pixels "2 3 jobs" V3DTOLDDISK=$wide V3DLISTS="$work/pixels/lists" VERTEXBYTES=1000000
none="$(python3 -I tools/toldjobs.py pixels "$work/scenes.txt" "$work/pixels/kept/told")"; some="$(python3 -I tools/toldjobs.py pixels "$work/scenes.txt" "$work/pixels/lists")"
case "$none" in "0 of "*) echo "pixels: $none";; *) echo "toldjobs: WRONG: pixels are written: $none"; failed=1;; esac
case "$some" in "0 of "*) echo "toldjobs: WRONG: no pixels are found where they are: $some"; failed=1;; *) echo "pixels: and $some";; esac
cp "$work/pixels/log" "$work/pixels/kept/told/lines.txt"; corners="$(PATCH="${V3DPATCH:-10}" python3 -B -I tools/jobcorners.py "$work/pixels/kept/told" "$work/pixels/corners.json" 2>&1 | tail -1)" || { echo "toldjobs: WRONG: $corners"; failed=1; }
echo "corners: $corners"; echo "$corners" | grep -q ' [1-9][0-9]* compared with the lines, 0 are not' || { echo "toldjobs: WRONG: the corners are not compared"; failed=1; }
for one in "room 6000000000,100000000000" "none 5000000000,100000000000" "none-share 40000000000,1000000000000" "old 6000000000,100000000000"; do
    read -r name disk <<< "$one"; mkdir -p "$work/$name/kept"; python3 -I tools/toldjobs.py makes "$work/$name/kept/told" "$work/$name/outside"
    way "$name" "2 3$([ "$name" = old ] || echo ' jobs')" V3DTOLDDISK="$disk"; is "$name" "${name%-*}"
done
mkdir -p "$work/link/kept"; python3 -I tools/toldjobs.py makes "$work/link/elsewhere" "$work/link/outside"; ln -s "$work/link/elsewhere" "$work/link/kept/told"
way link "2 3 jobs" V3DTOLDDISK=$wide; is link link; [ "$(ls "$work/link/elsewhere" | wc -l | tr -d ' ')" = 22 ] || { echo "toldjobs: WRONG: link: where it leads to $(ls "$work/link/elsewhere" | wc -l) things are there, and 22 were"; failed=1; }
[ $failed = 0 ] && echo "toldjobs: ok: what a told picture writes has no pixels, and the folder has its limits" || exit 1
