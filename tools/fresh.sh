#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# fresh.sh <soft.dylib>: behind the end of a program one picture of WindowServer's has the screen drawn anew, once (tools/fresh.m has the cases), by the plug-in in build/ on the V3D in software. Some 20 s, a case for each
# of four processes; next to no work for any of them.
#   fresh.sh planted <soft.dylib>    the plug-in with one mistake each, which this has to find
# V3DBUNDLE=<another plug-in>
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"
planted=""; [ "${1:-}" != planted ] || { planted=yes; shift; }
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"
work="$(mktemp -d "${TMPDIR:-/tmp}/fresh.XXXXXX")"; trap 'rm -rf "$work"' EXIT; ulimit -f 200000
export V3DBUNDLE="${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}" V3DCACHE="$work/programs"; mkdir -p "$V3DCACHE"
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O2 -g -fobjc-arc -fmodules -Wall -Wextra -Werror -Wno-unused-parameter -framework Foundation -framework Metal -framework IOKit -framework IOSurface tools/fresh.m "$soft" \
    -o "$work/fresh" 2>&1 | { grep -v "built for newer" || true; }
# the same program where an app lies, a helper within one, a browser's page and an extension
app="$work/Some.app/Contents/MacOS/some"; helper="$work/Some.app/Contents/Frameworks/helps"; page="$work/Some.app/Contents/MacOS/page.app/Contents/MacOS/page"; service="$work/a.xpc/Contents/MacOS/a"
for to in "$app" "$helper" "$page" "$service"; do mkdir -p "$(dirname "$to")"; cp "$work/fresh" "$to"; done
all() { # <plug-in>: a line for each case, and "bad" if one fails
    local bad="$work/bad.$RANDOM"
    one() { local said; said="$(mktemp "$work/said.XXXXXX")"; env V3DBUNDLE="$1" "${@:3}" > "$said" 2> /dev/null || touch "$bad"; tail -2 "$said" | sed "s/^fresh:/fresh: $2:/"; }
    ( one "$1" still V3DASWINDOWSERVER=1 "$work/fresh" still; one "$1" app V3DASWINDOWSERVER=1 "ASKS=?" "$work/fresh" still "$app" ) &
    ( one "$1" killed V3DASWINDOWSERVER=1 "$work/fresh" killed; one "$1" helper V3DASWINDOWSERVER=1 "ASKS=?" "$work/fresh" none "$helper"; one "$1" service V3DASWINDOWSERVER=1 "ASKS=?" "$work/fresh" none "$service" ) &
    ( one "$1" film V3DASWINDOWSERVER=1 "$work/fresh" film; one "$1" off V3DASWINDOWSERVER=1 V3DFRESH=0 "$work/fresh" none; one "$1" page V3DASWINDOWSERVER=1 "ASKS=?" "$work/fresh" none "$page" ) &
    ( one "$1" other V3DASWINDOWSERVER=1 "$work/fresh" other; one "$1" program "$work/fresh" none ) &
    wait
    ( one "$1" often V3DASWINDOWSERVER=1 "$work/fresh" often ) &
    ( one "$1" together V3DASWINDOWSERVER=1 "$work/fresh" together ) &
    ( one "$1" crowded V3DASWINDOWSERVER=1 "$work/fresh" crowded ) &
    wait; [ ! -e "$bad" ]
}
if [ -z "$planted" ]; then
    all "$V3DBUNDLE" && echo "fresh: ok: thirteen cases" || { echo "fresh: FAILED"; exit 1; }
    exit 0
fi
sdk="$(xcrun --sdk macosx --show-sdk-path)"; mkdir -p "$work/objects"
compiles() { xcrun clang -isysroot "$sdk" -mmacosx-version-min=26.5 -arch arm64 -O1 -fobjc-arc -fmodules -w -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -IBroadcomV3D71MTLDriver/mesa -Icompiler -c -o "$2" "$1"; }
n=0; for one in BroadcomV3D71MTLDriver/*.m BroadcomV3D71MTLDriver/*.c; do compiles "$one" "$work/objects/$(basename "$one").o" & n=$((n + 1)); [ $((n % ${JOBS:-2})) != 0 ] || wait; done; wait
plant() { # <name> <file> <what is there> <what is there instead>
    local own; own="$work/$(tr -c 'a-zA-Z0-9\n' - <<< "$1")"; mkdir -p "$own/objects"
    python3 -I - "BroadcomV3D71MTLDriver/$2" "$own/$2" "$3" "$4" <<'P' || { echo "$1: FAILED: there is no such place any more"; touch "$work/missed"; return 0; }
import sys
path, to, old, new = sys.argv[1:]; text = open(path).read()
if text.count(old) != 1: sys.exit(1)
open(to, "w").write(text.replace(old, new))
P
    cp -c "$work"/objects/*.o "$own/objects/"; compiles "$own/$2" "$own/objects/$2.o"
    cp -cR "$V3DBUNDLE" "$own/v.bundle"
    xcrun clang -isysroot "$sdk" -mmacosx-version-min=26.5 -arch arm64 -bundle -framework Foundation -framework Metal -framework IOKit -framework IOSurface -o "$own/v.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$own"/objects/*.o \
        "$own/v.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib" 2> "$own/link.txt" || { echo "$1: FAILED: it does not link: $(tail -1 "$own/link.txt")"; touch "$work/missed"; return 0; }
    codesign --force --sign - "$own/v.bundle" 2> /dev/null
    if all "$own/v.bundle" > "$own/said.txt" 2>&1; then echo "$1: NOT FOUND"; touch "$work/missed"; else echo "$1: found: $(grep -m 1 FAILED "$own/said.txt")"; fi
}
plant "it is told at once" BroadcomV3D71CommandQueue.m "early = now < ended + kMoment;" "early = NO;"
plant "it does not wait for a still moment" BroadcomV3D71CommandQueue.m "(early || now < before + kStill)" "early"
plant "in a film it waits for ever" BroadcomV3D71CommandQueue.m "(now < _freshSince + kLatest && (early || now < before + kStill))" "early || now < before + kStill"
plant "each picture is told" BroadcomV3D71CommandQueue.m "    _freshFor = early ? _freshFor : ended;" ""
plant "ends go by the limit of the draws that are left out" BroadcomV3D71CommandQueue.m "    if (fresh) {" "    if (fresh && BroadcomV3D71MissesTells(&_misses, clock_gettime_nsec_np(CLOCK_UPTIME_RAW), true)) {"
plant "no limit for ends" BroadcomV3D71CommandQueue.m " || (_freshAt != 0 && now < _freshAt + kBetween)" ""
plant "any buffer is told" BroadcomV3D71CommandQueue.m "never || !buffer.drewDisplay || " "never || "
# (that no other program does it is held twice, in -isFresh: and where a display's surface is noted: neither can be left out so that it shows)
plant "a helper counts" BroadcomV3D71Role.m "\".xpc/\", \".appex/\", \"/Frameworks/\", " ""
plant "a browser's page counts" BroadcomV3D71Role.m "app != NULL && strstr(app + 1, \".app/\") != NULL" "false"
plant "an app does not count" BroadcomV3D71Role.m "return strncmp(path, \"/System/Library/\", 16) != 0 || app != NULL;" "return NO;"
[ ! -e "$work/missed" ] && echo "fresh planted: ok, all found" || { echo "fresh planted: FAILED"; exit 1; }
