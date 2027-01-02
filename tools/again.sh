#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# again.sh <soft.dylib> [<case>...]: a failure is never for good, and the log does not fall silent about it: tools/again.m with the V3D in software and a compiler that fails when it is told to
# (tools/again-compiler.c), each case in a program of its own; and the rule for lines that come again, alone (tools/said.c). V3DBUNDLE=<another plug-in>. KEEP=<folder>: what came out stays there.
#   again.sh before <soft.dylib> <plug-in> [<case>...]    a plug-in from before a change: every case has to fail with it
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; before=""
[ "${1:-}" != before ] || { before="$(cd "${3:?the plug-in from before}" && pwd)"; set -- "$2" "${@:4}"; }
soft="$(cd "$(dirname "${1:?the V3D in software}")" && pwd)/$(basename "$1")"; shift
work="${KEEP:-$(mktemp -d "${TMPDIR:-/tmp}/again.XXXXXX")}"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work"; work="$(cd "$work" && pwd -P)"; rm -f "$work/bad"
[ $# != 0 ] || set -- log perf whole contents kernels checks seconds fair library number replaced server folder surface opening opengl rest slower long room deaf $([ -n "$before" ] || echo hardly closed keptoff) # (these were never otherwise)
# a copy of the plug-in whose compiler is ours, with the real one behind it
plugin="$work/v.bundle" sdk="$(xcrun --sdk macosx --show-sdk-path)"; rm -rf "$plugin"; cp -R "${before:-${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}}" "$plugin"; parts="$plugin/Contents/Frameworks"
mv "$parts/libBroadcomV3D71Compiler.dylib" "$parts/libReal.dylib"; install_name_tool -id @loader_path/libReal.dylib "$parts/libReal.dylib" 2> /dev/null; codesign -f -s - "$parts/libReal.dylib" 2> /dev/null
/usr/bin/python3 -I tools/made.py like "$parts/libReal.dylib" "$work/made.c" 2> /dev/null || : > "$work/made.c" # (and it says which making it is, as the real one does; one from before says nothing)
xcrun clang -isysroot "$sdk" -mmacosx-version-min=26.5 -arch arm64 -O1 -g -Wall -Wextra -Icompiler -dynamiclib -install_name @loader_path/../Frameworks/libBroadcomV3D71Compiler.dylib \
    -Wl,-reexport_library,"$parts/libReal.dylib" tools/again-compiler.c "$work/made.c" -o "$parts/libBroadcomV3D71Compiler.dylib"
codesign -f -s - "$parts/libBroadcomV3D71Compiler.dylib" "$plugin" 2> /dev/null
xcrun clang -mmacosx-version-min=26.5 -arch arm64 -O1 -g -fobjc-arc -fmodules -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations -framework Foundation -framework Metal tools/again.m -o "$work/again"
boxed=()
run() { # <case> <setting>... (perl is the system's, which loses DYLD_INSERT_LIBRARIES: so it is set in there)
    local name="$1" code=0; shift
    env V3DCACHE= V3DBUNDLE="$plugin" "$@" ${boxed[@]+"${boxed[@]}"} perl -e '$ENV{DYLD_INSERT_LIBRARIES} = shift; alarm 280; exec @ARGV' "$soft" "$work/again" "$name" > "$work/$name.txt" 2> "$work/$name.log" || code=$?
    judge "$name" $code
}
judge() { # <case> <exit code>: by its text
    local name="$1" code="$2"
    if [ -n "$before" ]; then
        if [ $code != 0 ] && grep -q "WRONG" "$work/$name.txt"; then echo "$name: seen, as it has to be: $(grep -c "WRONG" "$work/$name.txt") of $(grep -c "^again: $name: " "$work/$name.txt")"; grep "WRONG" "$work/$name.txt" | cut -c1-230
        else echo "$name: FAILED: with the plug-in from before exit $code and nothing wrong: $(tail -1 "$work/$name.txt")"; touch "$work/bad"; fi
    else
        grep "^again: $name: " "$work/$name.txt" | cut -c1-330 || true
        [ $code = 0 ] || { echo "$name: FAILED: exit $code: $(tail -1 "$work/$name.txt") $(tail -1 "$work/$name.log" | cut -c1-200)"; touch "$work/bad"; }
    fi
}
if [ -z "$before" ]; then
    xcrun clang -O2 -Wall -Wextra -Werror -IBroadcomV3D71 -IBroadcomV3D71MTLDriver -o "$work/said" tools/said.c
    "$work/said" > "$work/said.txt" && echo "said.c: $(tail -1 "$work/said.txt")" || { echo "said.c: FAILED"; grep WRONG "$work/said.txt" || true; touch "$work/bad"; }
fi
for name in "$@"; do
    case "$name" in
    log) run log;;
    perf) run perf V3DPERF=1;;
    whole|contents) run "$name" V3DLATE=1;;
    kernels) run kernels V3DLATE=1; run kernels V3DLATE=1 V3DQUICK=0;;
    checks) mkdir -p "$work/kept"; run checks V3DCACHE="$work/kept"; run checked V3DCACHE="$work/kept";;
    seconds) run seconds V3DKNOWNNOW=1;;
    fair) run fair V3DLATE=1;;
    library) run library V3DLATE=1;;
    number) rm -rf "${work:?}/numbers"; mkdir -p "$work/numbers"; run number V3DCACHE="$work/numbers"; chmod 755 "$parts/libBroadcomV3D71Compiler.dylib"; run numbered V3DCACHE="$work/numbers";;
    replaced|server|closed) # with the real compiler alone, as ours finds it by where it lies itself; and one of another version, which says so
        rm -rf "${work:?}/$name.bundle"; cp -R "${before:-${V3DBUNDLE:-$root/build/BroadcomV3D71MTLDriver.bundle}}" "$work/$name.bundle"
        printf '%s\n' '#include "pipeline.h"' '#include <stdlib.h>' 'V3DC_SHOWN struct v3dc_pipeline *v3dc_pipeline_create(const void *v, size_t n, const void *f, size_t m, const struct v3dc_options *o)' \
            '{ struct v3dc_pipeline *p = calloc(1, sizeof(*p)); p->version = V3DC_VERSION + 1; (void)v; (void)n; (void)f; (void)m; (void)o; return p; }' 'V3DC_SHOWN void v3dc_pipeline_free(struct v3dc_pipeline *p) { free(p); }' \
            | xcrun clang -isysroot "$sdk" -mmacosx-version-min=26.5 -arch arm64 -O1 -Wall -Wextra -Icompiler -dynamiclib -x c - -o "$work/other.dylib"
        [ "$name" != server ] || boxed=(V3DASWINDOWSERVER=1 sandbox-exec -p '(version 1)(allow default)(deny file-map-executable)(allow file-map-executable (subpath "/"))') # (a file that was taken away is in no folder)
        run "$name" V3DBUNDLE="$work/$name.bundle" OTHER="$work/other.dylib"; boxed=();;
    folder) rm -rf "${work:?}/user"; run folder V3DSOFTFOLDER="$work/user";;
    surface|opening) run "$name";;
    rest|hardly) run "$name" V3DPERF=1 V3DSOFTMICROS=20000;;
    room) run room V3DPERF=1 V3DSOFTMICROS=176000+-1000;;
    slower) run slower V3DPERF=1 V3DSOFTMICROS=20000+500;;
    long) run long V3DPERF=1 V3DSOFTMICROS=100000+2500;;
    deaf) run deaf V3DSOFTDEAF=1;;
    opengl) # Apple's converter for the functions of OpenGL does not load three times, and all drawings of tools/opengl/drawings.c are made by its renderer with our device: the last ten have to be as those of a run without that
        gl="$work/gl"; rm -rf "${gl:?}"; mkdir -p "$gl/right" "$gl/lacks"
        xcrun clang -Wno-deprecated-declarations -framework OpenGL -o "$gl/drawings" tools/opengl/drawings.c; xcrun clang -O1 -Wall -Wextra -dynamiclib -o "$gl/lacks.dylib" tools/again-library.c
        drawings=(); while read -r d; do drawings+=("$d"); done < <(LIST=1 "$gl/drawings")
        draws() { # <folder> <libraries to be put in> [<setting>...]
            local to="$1" libraries="$2"; shift 2
            env V3DNUMBER=1 V3DCACHE= V3DLOG=1 V3DBUNDLE="$plugin" "$@" perl -e '$ENV{DYLD_INSERT_LIBRARIES} = shift; alarm 120; exec @ARGV' "$libraries" "$gl/drawings" "$gl/$to" "${drawings[@]}" > "$gl/$to.txt" 2> "$gl/$to.log" || true
        }
        draws right "$soft"; draws lacks "$soft:$gl/lacks.dylib" LACKS=libGLDPlugin:3
        all=${#drawings[@]} early=0 late=0; for ((k = 0; k < all; k++)); do cmp -s "$gl/right/${drawings[k]}.rgba" "$gl/lacks/${drawings[k]}.rgba" || { [ $k -lt $((all - 10)) ] && early=$((early + 1)) || late=$((late + 1)); }; done
        wanted="$(sed -n 's/^lacks: .* wanted \([0-9]*\) times$/\1/p' "$gl/lacks.log")" code=0
        { [ $early -gt 0 ] && [ $late = 0 ] && [ "${wanted:-0}" = 4 ] && [ "$(ls "$gl/right" | wc -l)" -eq $all ] && v=ok || { v=WRONG; code=1; }
          echo "again: opengl: $v: a converter that does not load three times is asked for ${wanted:-0} times (4): of the first $((all - 10)) drawings $early are missing or wrong, of the last ten $late (0)"; } > "$work/opengl.txt"
        : > "$work/opengl.log"; judge opengl $code;;
    keptoff)
        real="$(cd "$work" && pwd -P)"; mkdir -p "$work/none"
        printf '(version 1)\n(allow default)\n(deny file-read* file-map-executable (literal "%s/v.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib"))\n(deny file-read* file-write* (subpath "%s/none"))\n' "$real" "$real" > "$work/none.sb"
        boxed=(sandbox-exec -f "$work/none.sb"); run keptoff V3DLATE=1 V3DSOFTFOLDER="$work/none"; boxed=();;
    *) echo "again: there is no case $name" >&2; exit 2;;
    esac
done
rm -rf "$plugin"
[ ! -e "$work/bad" ] && echo "again: ok" || { echo "again: FAILED"; exit 1; }
