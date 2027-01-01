#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# profile.sh: the compiler built with a profile: with what a build that counts has run for real functions, clang lays out and inlines what is run often.
# The programs that come out are the same to the last byte (compare says so). The profile is as good as the functions are like those that processes ask for.
#   profile.sh make [<folder>...]      builds one that counts, beside the one in use (build/*/*-counted), and has it compile the functions of this project's own tests: all of tools/*.metal and random ones
#                                      (tools/profile.c, tools/counts.py). With folders: what was asked for in them instead (*.v3dca, as tools/given.sh collect leaves them), which has macOS's functions in it:
#                                      its counts are not for others. Says the profile's name in build/profile
#   profile.sh keep <profile>          the one that comes with the project from now on: into compiler/profile/, which has one. Only one that was made without folders
#   profile.sh use <profile>|none      from now on tools/llvm.sh, mesa-plugin.sh and compiler.sh build with it, or as always; builds all three, and the bundle
#   profile.sh compare <bundle> <other bundle> <folder>...    are the programs the same, and how much work were they
# A profile is only good for the sources that it was made with (what has changed since is built without), so it is made last; and the programs that come with
# the plug-in after it (tools/given.sh make). It changes no program, so what is kept stays in use (compiler/made.txt). It has names and numbers of our compiler, LLVM and Mesa, nothing of
# macOS, and no folder of the machine that it was made on (keep looks). Another clang than the one that made it may not be able to read it: then everything is built without, and a line says so
set -euo pipefail; cd "$(dirname "$0")/.."; root="$(pwd -P)"; tool="$root/build/given"; mkdir -p build/logs build/profile
fail() { echo "profile.sh: FAILED: $*" >&2; exit 1; }
library=Contents/Frameworks/libBroadcomV3D71Compiler.dylib

# all_of <log> <bundle> <folder>...: has the bundle's compiler make everything, nothing found and nothing kept but in V3DCACHE; the sum of its work
all_of() {
    local log="$1" bundle="$2"; shift 2
    [ -x "$tool" ] || fail "no build/given: tools/build-plugin.sh"
    [ ! -d "$bundle/Contents/Resources/Programs" ] || fail "$bundle has programs itself, and would compile nothing"
    find "$@" -type f -name '*.v3dca' -print0 | LC_ALL=C sort -z > build/profile/list
    [ -s build/profile/list ] || fail "nothing was asked for in $*"
    env -u V3DASKED -u V3DFAILED nice -n 10 xargs -0 -n 500 "$tool" "$bundle" make 10 < build/profile/list > "$log" 2>&1 || { grep -m 5 FAILED "$log"; fail "see $log"; }
    awk '/^given: / {made += $2; not += $4; m += $(NF - 5); c += $(NF - 2)} END {printf "%d made, %d not, %.1f million instructions, %.1f million cycles\n", made, not, m, c}' "$log"
}

# ours <bundle that counts>: has its compiler make this project's own functions, as they lie in tools/
ours() {
    local f name t="$root/build/profile/functions" folders=(); rm -rf "$t"; mkdir "$t"
    LLVM_PROFILE_FILE=/dev/null xcrun clang -O2 -arch arm64 -mmacosx-version-min=26.5 -Icompiler -Wall -Wextra -o "$t/profile" tools/profile.c
    python3 -I tools/counts.py 69 60 > "$t/random.metal"
    for f in tools/*.metal "$t/random.metal"; do
        name="$(basename "$f" .metal)"; mkdir "$t/$name"
        LLVM_PROFILE_FILE=/dev/null xcrun metal -w -mmacosx-version-min=26.0 -o "$t/$name.metallib" "$f" 2> /dev/null || { echo "left out, as it is none by itself: $f"; continue; }
        LLVM_PROFILE_FILE=/dev/null build/library build/BroadcomV3D71MTLDriver.bundle "$t/$name.metallib" "$t/$name" > /dev/null; folders+=("$t/$name")
    done
    nice -n 10 "$t/profile" "$1/$library" "${folders[@]}" 2> build/logs/counted-run.txt || fail "nothing was compiled: build/logs/counted-run.txt"
    rm -rf "$t"
}

case "${1:-}" in
make)
    shift
    for script in llvm mesa-plugin compiler; do PROFILE=make "tools/$script.sh" > "build/logs/counted-$script.txt" 2>&1 || { tail -5 "build/logs/counted-$script.txt"; fail "tools/$script.sh"; }; done
    counting=build/profile/counted.bundle; rm -rf "$counting" build/profile/raw; mkdir build/profile/raw
    cp -R build/BroadcomV3D71MTLDriver.bundle "$counting"; rm -rf "$counting/Contents/Resources/Programs"
    cp build/compiler/plugin-counted/libBroadcomV3D71Compiler.dylib "$counting/$library"; codesign --force --sign - "$counting/$library" "$counting" 2> /dev/null
    export LLVM_PROFILE_FILE="$root/build/profile/raw/%p.profraw"
    if [ $# = 0 ]; then ours "$counting"; else V3DCACHE="" all_of build/logs/counted-run.txt "$counting" "$@"; fi
    unset LLVM_PROFILE_FILE
    [ -n "$(find build/profile/raw -name '*.profraw' -size +100k)" ] || fail "nothing was counted"
    xcrun llvm-profdata merge -o build/profile/new.profdata build/profile/raw/*.profraw; rm -rf build/profile/raw
    name="$(shasum -a 256 build/profile/new.profdata | cut -c1-16).profdata"; mv build/profile/new.profdata "build/profile/$name"
    [ $# != 0 ] || echo "${name%.profdata}" >> build/profile/ours # (keep takes no other)
    xcrun llvm-profdata show "build/profile/$name" | grep -E "Total functions|Maximum function count"
    echo "build/profile/$name: $(stat -f %z "build/profile/$name") bytes. tools/profile.sh use $name";;
keep)
    [ $# = 2 ] || fail "keep <profile>"; name="${2##*/}"; [ -f "build/profile/$name" ] || fail "there is no build/profile/$name"
    grep -qxF "${name%.profdata}" build/profile/ours 2>/dev/null || fail "$name was made of other functions than ours, or nobody knows of which"
    names="$(mktemp "${TMPDIR:-/tmp}/profile.XXXXXX")"; trap 'rm -f "$names"' EXIT; xcrun llvm-profdata show --all-functions "build/profile/$name" > "$names"
    ! grep -q '/' "$names" || fail "$name has names of folders in it: $(grep -m 1 '/' "$names")"
    mkdir -p compiler/profile; rm -f compiler/profile/*.profdata; cp "build/profile/$name" compiler/profile/; rm -f build/profile/use
    echo "compiler/profile/$name";;
use)
    [ $# = 2 ] || fail "use <profile>|none"
    if [ "$2" = none ]; then rm -f build/profile/use
    else
        [ -f "build/profile/${2##*/}" ] || fail "there is no build/profile/${2##*/}"
        echo "${2##*/}" > build/profile/use
    fi
    for script in llvm mesa-plugin compiler build-plugin; do "tools/$script.sh" > "build/logs/profile-$script.txt" 2>&1 || { tail -5 "build/logs/profile-$script.txt"; fail "tools/$script.sh"; }; done
    grep "^build/compiler/libBroadcom" build/logs/profile-compiler.txt;;
compare)
    [ $# -ge 4 ] || fail "compare <bundle> <other bundle> <folder>..."; one="$2"; other="$3"; shift 3
    t="$(mktemp -d "$root/build/profile/compare.XXXXXX")"; trap 'rm -rf "$t"' EXIT
    cp -R "$one" "$t/one.bundle"; cp -R "$other" "$t/other.bundle"; rm -rf "$t"/*.bundle/Contents/Resources/Programs
    # the other's file says that it is of the one's making: then what it makes has the same names (struct v3dc_made)
    read -r _ making _ sources _ <<< "$(/usr/bin/python3 -I tools/made.py read "$t/one.bundle/$library")"
    /usr/bin/python3 -I tools/made.py set "$t/other.bundle/$library" making="$making" sources="$sources"
    codesign --force --sign - "$t/other.bundle/$library" "$t/other.bundle" 2> /dev/null
    for which in one other; do
        mkdir "$t/$which"; V3DCACHE="$t/$which" all_of "build/logs/compare-$which.txt" "$t/$which.bundle" "$@" > /dev/null
        for round in 1 2 3; do V3DCACHE="" all_of "build/logs/compare-$which.txt" "$t/$which.bundle" "$@"; done | sort -t, -k4 -n | head -1 | sed "s/^/$which: /"
    done
    files="$(find "$t/one" -type f | wc -l | tr -d ' ')"
    [ "$files" -gt 0 ] || fail "no programs were made"
    diff -rq "$t/one" "$t/other" > build/logs/compare.txt || { head -5 build/logs/compare.txt; fail "$(wc -l < build/logs/compare.txt | tr -d ' ') of $files files differ"; }
    echo "the same to the last byte: $files files";;
*) sed -n '5,15p' "$0"; exit 2;;
esac
