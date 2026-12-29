#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# profile.sh: the compiler built with a profile: with what a build that counts has run for real functions, clang lays out and inlines what is run often.
# The programs that come out are the same to the last byte (compare says so). The profile is as good as the functions are like those that processes ask for.
#   profile.sh make <folder>...        builds one that counts, beside the one in use (build/*/*-counted), has it compile everything
#                                      that was asked for (*.v3dca, as tools/given.sh collect leaves them), and says the profile's name in build/profile
#   profile.sh use <profile>|none      from now on tools/llvm.sh, mesa-plugin.sh and compiler.sh build with it, or as always; builds all three, and the bundle
#   profile.sh compare <bundle> <other bundle> <folder>...    are the programs the same, and how much work were they
# A profile is only good for the sources that it was made with (what has changed since is built without), so it is made last; and the programs that come with
# the plug-in after it (tools/given.sh make), for each build has a number of its own. It has names and numbers of our compiler, LLVM and Mesa, nothing of
# macOS; it stays in build/ all the same.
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

case "${1:-}" in
make)
    [ $# -ge 2 ] || fail "make <folder>..."; shift
    for script in llvm mesa-plugin compiler; do PROFILE=make "tools/$script.sh" > "build/logs/counted-$script.txt" 2>&1 || { tail -5 "build/logs/counted-$script.txt"; fail "tools/$script.sh"; }; done
    counting=build/profile/counted.bundle; rm -rf "$counting" build/profile/raw; mkdir build/profile/raw
    cp -R build/BroadcomV3D71MTLDriver.bundle "$counting"; rm -rf "$counting/Contents/Resources/Programs"
    cp build/compiler/plugin-counted/libBroadcomV3D71Compiler.dylib "$counting/$library"; codesign --force --sign - "$counting/$library" "$counting" 2> /dev/null
    V3DCACHE="" LLVM_PROFILE_FILE="$root/build/profile/raw/%p.profraw" all_of build/logs/counted-run.txt "$counting" "$@"
    [ -n "$(find build/profile/raw -name '*.profraw' -size +100k)" ] || fail "nothing was counted"
    xcrun llvm-profdata merge -o build/profile/new.profdata build/profile/raw/*.profraw; rm -rf build/profile/raw
    name="$(shasum -a 256 build/profile/new.profdata | cut -c1-16).profdata"; mv build/profile/new.profdata "build/profile/$name"
    xcrun llvm-profdata show "build/profile/$name" | grep -E "Total functions|Maximum function count"
    echo "build/profile/$name: $(stat -f %z "build/profile/$name") bytes. tools/profile.sh use $name";;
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
    # the other's file gets the number of the one: then what it makes has the same names (readNumbers() in BroadcomV3D71Compiler.m)
    /usr/bin/python3 -I - "$t/one.bundle/$library" "$t/other.bundle/$library" <<'P'
import struct, sys
def number(data):
    at = struct.unpack_from(">5I", data, 8)[2] + 32
    while struct.unpack_from("<I", data, at)[0] != 0x1B:  # LC_UUID
        at += struct.unpack_from("<I", data, at + 4)[0]
    return slice(at + 8, at + 24)
one, other = (bytearray(open(name, "rb").read()) for name in sys.argv[1:])
other[number(other)] = one[number(one)]
open(sys.argv[2], "wb").write(other)
P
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
