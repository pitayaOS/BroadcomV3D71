#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# given.sh: kept programs that come with the plug-in, so that not each user and each app in a sandbox compiles what all others have compiled
# (folderOfGiven() in BroadcomV3D71Compiler.m). They hold for one build of the compiler: made last, and again after each new build.
#   given.sh collect <to> <from>...   what processes have asked for with the boot argument v3dasked=1, into the folder <to>. <from>: a disk image of macOS (only
#                                     read), a folder that has it somewhere inside, or a file with what `given.sh guest` printed there (a console's log)
#   given.sh guest                    says the command for the machine itself, which writes all that was asked for to its terminal
#   given.sh make <folder>...         makes the programs of what was asked for with build/BroadcomV3D71MTLDriver.bundle, on this Mac, and puts them into
#                                     build/pi/BroadcomV3D71MTLDriver.bundle in the place of those that it had. The bundle is signed again.
#                                     GPUS="7 10": for V3D 7.1.7 and 7.1.10. BUNDLE=<bundle>: into another one of the same build
#   given.sh test                     all of it with functions of our own, and in a sandbox; needs no GPU
# What was asked for has macOS's functions in it, and the programs are made from them: neither goes into git, nor does such a bundle.
set -euo pipefail; cd "$(dirname "$0")/.."; root="$(pwd -P)"
maker="$root/build/BroadcomV3D71MTLDriver.bundle"; tool="$root/build/given"

fail() { echo "given.sh: FAILED: $*" >&2; exit 1; }
number() { dwarfdump --uuid "$1/Contents/Frameworks/libBroadcomV3D71Compiler.dylib" 2>/dev/null | awk 'NR == 1 {print $2}'; }
count() { find "$1" -type f -name "$2" | wc -l | tr -d ' '; }

# from_folder <folder> <to>: each file once, whoever has it
from_folder() { find "$1" -type f -name '*.v3dca' -exec cp -f {} "$2/" \; 2>/dev/null || true; }

from_image() (
    disk="$(hdiutil attach -readonly -imagekey diskimage-class=CRawDiskImage -nobrowse -nomount "$1" 2>/dev/null | awk '/GUID_partition_scheme/ {print $1}')"
    [ -n "$disk" ] || fail "$1 is no disk image"
    mount="$(mktemp -d "$root/build/given-mount.XXXXXX")"
    trap 'diskutil unmount "$mount" > /dev/null 2>&1 || true; hdiutil detach "$disk" > /dev/null 2>&1 || echo "COULD NOT DETACH $disk" >&2; rmdir "$mount" 2>/dev/null || true' EXIT
    store="$(diskutil list "$disk" | awk '$2 == "Apple_APFS" {print $NF}')"
    data="$(diskutil apfs list | awk -v store="$store" '
        /APFS Physical Store Disk/ {mine = ($NF == store)} /APFS Volume Disk/ {match($0, /disk[0-9]+s[0-9]+/); volume = substr($0, RSTART, RLENGTH)} mine && /Name:/ && $2 == "Data" && !found++ {print volume}')"
    [ -n "$data" ] || fail "no Data volume on $1"
    diskutil mount readOnly nobrowse -mountPoint "$mount" "$data" > /dev/null
    from_folder "$mount/private/var/folders" "$2"
)

# A console's log: what lies between the two lines, without what the console has added at the ends of lines
from_log() (
    unpacked="$(mktemp -d "$root/build/given-log.XXXXXX")"; trap 'rm -rf "$unpacked"' EXIT
    tr -d '\r' < "$1" | sed -n '/^BEGIN v3dasked/,/^END v3dasked/p' | grep -v v3dasked | base64 -D 2>/dev/null | tar -xzf - -C "$unpacked" \
        || fail "$1 has no whole answer to the command of given.sh guest"
    from_folder "$unpacked" "$2"
)

collect() {
    local to="$1" from before; shift; mkdir -p "$to"
    for from in "$@"; do
        before="$(count "$to" '*.v3dca')"
        if [ -d "$from" ]; then from_folder "$from" "$to"
        elif [ "$(dd if="$from" bs=1 skip=512 count=8 2>/dev/null)" = "EFI PART" ]; then from_image "$from" "$to"
        elif [ -f "$from" ]; then from_log "$from" "$to"
        else fail "there is no $from"; fi
        echo "$from: $(($(count "$to" '*.v3dca') - before)) more"
    done
    echo "$to: $(count "$to" '*.v3dca') files, $(du -sk "$to" | cut -f1) KB"
}

# make_programs <bundle that makes them> <bundle that gets them> <folder>...
make_programs() {
    local with="$1" into="$2" made log=build/logs/given.txt patch; shift 2
    [ -x "$tool" ] || fail "no build/given: tools/build-plugin.sh"
    [ -n "$(number "$with")" ] && [ "$(number "$with")" = "$(number "$into")" ] || fail "$into has not the compiler of $with"
    [ ! -d "$with/Contents/Resources/Programs" ] || fail "$with has programs itself, and would make none: tools/build-plugin.sh"
    mkdir -p build/logs; made="$(mktemp -d "$root/build/given-made.XXXXXX")"; : > "$log"
    find "$@" -type f -name '*.v3dca' -print0 | LC_ALL=C sort -z > "$made/list"
    [ -s "$made/list" ] || { rm -rf "$made"; fail "nothing was asked for in $*"; }
    mkdir "$made/programs"
    for patch in ${GPUS:-7 10}; do
        env -u V3DASKED -u V3DFAILED V3DCACHE="$made/programs" nice -n 10 xargs -0 -n 500 "$tool" "$with" make "$patch" < "$made/list" >> "$log" 2>&1 \
            || { grep -m 5 "FAILED" "$log"; rm -rf "$made"; fail "for V3D 7.1.$patch, see $log"; }
    done
    rm -rf "$into/Contents/Resources/Programs"; mkdir -p "$into/Contents/Resources/Programs"
    find "$made/programs" -maxdepth 1 -type f -name '*.v3dc*' -exec cp {} "$into/Contents/Resources/Programs/" \;
    rm -rf "$made"
    chmod 755 "$into/Contents/Resources/Programs"; find "$into/Contents/Resources/Programs" -type f -exec chmod 644 {} +
    codesign --force --sign - "$into" 2> /dev/null
    awk '/^given: / {made += $2; not += $4} END {print "made " made ", " not " do not compile"}' "$log"
    # who asked, and for how many (each for each GPU)
    sed -nE 's/^(made|does not compile) (.*): (pipeline|kernel|check|keys) .*/\2/p' "$log" | sort | uniq -c | sort -rn | head -20
    echo "$into: $(count "$into/Contents/Resources/Programs" '*') files, $(cat "$into"/Contents/Resources/Programs/* | wc -c | awk '{print int($1 / 1024)}') KB, on the disk $(du -sk "$into/Contents/Resources/Programs" | cut -f1) KB"
}

# The test. Programs that were made from what was asked for are the very files that the process had made itself; with them a process whose own folder is
# empty, or that may write nowhere, compiles nothing; damaged ones and those of another compiler are not taken.
test_all() {
    local plain="$maker" functions="$root/build/scenes.metallib" bad=0 said
    t="$(mktemp -d "$root/build/given-test.XXXXXX")"; trap 'rm -rf "$t"' EXIT
    ask() { local bundle="$1"; shift; env -u V3DCACHE -u V3DASKED V3DKEYED=1 "$@" "$tool" "$bundle" ask "$functions" 2>&1; }
    check() { if [ "$1" = 0 ]; then echo "given: $2"; else echo "given: FAILED: $2${3:+: $3}"; bad=$((bad + 1)); fi; }
    holds() { grep -q "$1" <<< "$2" && echo 0 || echo 1; }
    mkdir "$t/own" "$t/empty" "$t/again" "$t/others"; cp -R "$plain" "$t/given.bundle"

    said="$(ask "$plain" V3DCACHE="$t/own" V3DASKED=1)"; check "$(holds "10 pipelines and 4 kernels of 14, the compiler was loaded, SIMD groups of 32" "$said")" "a process asks, and compiles" "$said"
    collect "$t/asked" "$t/own" > /dev/null
    said="$(cd "$t/own" && find . -name '*.v3dca' -print | tar -czf - -T - | base64 | fold -w 120)"
    printf 'noise\r\nBEGIN v3dasked\r\n%s\r\nEND v3dasked\r\nnoise\r\n' "$said" > "$t/console.log"; collect "$t/told" "$t/console.log" > /dev/null
    check "$(diff -r "$t/asked" "$t/told" > /dev/null && [ "$(count "$t/asked" '*.v3dca')" -gt 20 ] && echo 0 || echo 1)" "the same comes out of a console's log"
    make_programs "$plain" "$t/given.bundle" "$t/asked" > "$t/made.txt"
    local programs="$t/given.bundle/Contents/Resources/Programs" file different=0 compared=0
    for file in "$t"/own/*.v3dc*; do
        cmp -s "$file" "$programs/${file##*/}" || different=$((different + 1)); compared=$((compared + 1))
    done
    check "$([ "$different" = 0 ] && [ "$compared" -gt 20 ] && echo 0 || echo 1)" "$compared files are those that the process made itself, for V3D 7.1.10" "$different differ"
    check "$([ "$(count "$programs" '*.v3dc')" = "$((2 * $(count "$t/own" '*.v3dc')))" ] && echo 0 || echo 1)" "and as many programs are for V3D 7.1.7"
    check "$(codesign --verify --strict "$t/given.bundle" 2>/dev/null && echo 0 || echo 1)" "the bundle's signature holds"

    said="$(ask "$t/given.bundle" V3DCACHE="$t/empty")"; check "$(holds "14, the compiler was not loaded, SIMD groups of 32" "$said")" "a process with an empty folder compiles nothing" "$said"
    check "$([ "$(count "$t/empty" '*')" = 0 ] && echo 0 || echo 1)" "and writes nothing into it"
    said="$(ask "$t/given.bundle" V3DCACHE=)"; check "$(holds "the compiler was loaded" "$said")" "with V3DCACHE empty it compiles all the same" "$said"

    # In a sandbox: Apple's own rules for all programs with a GPU (system.sb), with the bundle's folder in the place of /Library/GPUBundles, which they let everybody read
    cat > "$t/rules.sb" <<'RULES'
(version 1)
(deny default)
(import "system.sb")
(system-graphics)
(allow process-exec* (literal (param "TOOL")))
(allow file-read* (literal (param "TOOL")) (literal (param "FUNCTIONS")))
(allow file-read* file-test-existence (subpath (param "BUNDLE")))
RULES
    check "$(grep -A 2 "file-read\* file-test-existence" /System/Library/Sandbox/Profiles/system.sb | grep -q '/Library/GPUBundles' && echo 0 || echo 1)" "Apple's rules let programs with a GPU read /Library/GPUBundles"
    sandboxed() { env -u V3DCACHE -u V3DASKED V3DKEYED=1 "${@:2}" sandbox-exec -f "$t/rules.sb" -D TOOL="$tool" -D FUNCTIONS="$functions" -D BUNDLE="$1" "$tool" "$1" ask "$functions" 2>&1; }
    said="$(sandboxed "$t/given.bundle")"; check "$(holds "14, the compiler was not loaded, SIMD groups of 32" "$said")" "a process in a sandbox that may write nowhere compiles nothing" "$said"
    said="$(sandboxed "$plain")"; check "$(holds "14, the compiler was loaded, SIMD groups of 32" "$said")" "without the programs it compiles" "$said"

    for file in "$programs"/*.v3dc; do printf '\377' | dd of="$file" bs=1 seek=300 conv=notrunc 2>/dev/null; done
    said="$(ask "$t/given.bundle" V3DCACHE="$t/again")"
    check "$(holds "14, the compiler was loaded, SIMD groups of 32" "$said")" "damaged programs are not taken" "$said"
    different=0; for file in "$t"/again/*.v3dc; do cmp -s "$file" "$t/own/${file##*/}" || different=$((different + 1)); done
    check "$([ "$different" = 0 ] && [ "$(count "$t/again" '*.v3dc')" -gt 10 ] && echo 0 || echo 1)" "but made anew, the same"

    # Another build has other names. The number that they are made of is the one of the file's first part, whichever part a process loads
    local which
    for which in 0 1 "0 1"; do
        rm -rf "$t/other.bundle"; cp -R "$t/given.bundle" "$t/other.bundle"; rm -rf "$t/other.bundle/Contents/Resources/Programs"
        /usr/bin/python3 -I - "$t/other.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib" "$which" <<'PY'
import struct, sys
data = bytearray(open(sys.argv[1], "rb").read())
for part in map(int, sys.argv[2].split()):
    at = struct.unpack_from(">5I", data, 8 + 20 * part)[2] + 32
    while struct.unpack_from("<I", data, at)[0] != 0x1B:  # LC_UUID
        at += struct.unpack_from("<I", data, at + 4)[0]
    data[at + 8] ^= 0xFF
open(sys.argv[1], "wb").write(data)
PY
        codesign --force --sign - "$t"/other.bundle/Contents/Frameworks/*.dylib "$t/other.bundle" 2> /dev/null
        rm -rf "$t/others"; cp -R "$t/own" "$t/others"; said="$(ask "$t/other.bundle" V3DCACHE="$t/others")"
        if [ "$which" = 1 ]; then check "$(holds "the compiler was not loaded" "$said")" "another number in the file's second part alone changes no name" "$said"
        else check "$(holds "the compiler was loaded" "$said")" "another build's programs are not taken" "$said"; fi
        [ "$which" != "0 1" ] || cp "$t"/other.bundle/Contents/Frameworks/*.dylib "$t/other.dylib"
    done
    # The loader may take another part of the compiler than of the plug-in: that is no other build. (macOS 27.2 does so for a plug-in and a tool of arm64 alone)
    rm -rf "$t/part.bundle"; cp -R "$plain" "$t/part.bundle"; lipo -thin arm64 -output "$t/part.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$plain/Contents/MacOS/BroadcomV3D71MTLDriver"
    lipo -thin arm64 -output "$t/given-arm64" "$tool"; codesign --force --sign - "$t/part.bundle" "$t/given-arm64" 2> /dev/null; mkdir "$t/part"
    said="$(env -u V3DASKED V3DKEYED=1 V3DCACHE="$t/part" "$t/given-arm64" "$t/part.bundle" ask "$functions" 2>&1)" || true
    check "$([ "$(count "$t/part" '*.v3dc')" = "$(count "$t/own" '*.v3dc')" ] && echo 0 || echo 1)" "a plug-in for arm64 alone keeps what it compiles" "$said"
    # And a build that is put there while a process runs, after its pipelines were found and before it asks for kernels
    rm -rf "$t/others"; cp -R "$t/own" "$t/others"; rm "$t"/others/*.v3dcc "$t"/others/asked/*; cp -R "$plain" "$t/swapped.bundle"
    said="$(ask "$t/swapped.bundle" V3DLOG=1 V3DCACHE="$t/others" GIVENSWAP="$t/other.dylib"$'\n'"$t/swapped.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib")"
    check "$(holds "is another by now" "$said")" "a build that comes while a process runs is noticed" "$said"
    check "$([ "$(count "$t/others" '*.v3dcc')" = 0 ] && echo 0 || echo 1)" "and nothing that it makes is written"
    # One of another version has other structures: whoever hands it ours, or reads its own as ours, ends sooner or later. It is asked which it is, and no more
    cat > "$t/version.c" <<'C'
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define CALLED() fprintf(stderr, "%s of another version was called\n", __func__)
void *v3dc_pipeline_create(const void *v, size_t n, const void *f, size_t m, const void *options) { uint32_t *p = calloc(1, 8192); if (options) CALLED(); *p = ~0u; return p; }
void v3dc_pipeline_free(void *p) { free(p); }
_Bool v3dc_function_keys(const void *b, size_t n, void *keys) { CALLED(); memset(keys, 0x41, 16384); return 1; }
_Bool v3dc_kernel_check(const void *b, size_t n, const void *o, char *error) { CALLED(); return 1; }
void *v3dc_kernel_create(const void *b, size_t n, const void *o) { CALLED(); return calloc(1, 8192); }
void v3dc_kernel_free(void *k) { free(k); }
uint32_t v3dc_kernel_dispatch(const void *k, uint32_t p, const uint32_t *g, uint32_t c, uint32_t *cfg) { CALLED(); return 1; }
void v3dc_keep_functions(void *find, void *keep) { CALLED(); }
C
    xcrun clang -arch arm64 -arch arm64e -mmacosx-version-min=26.5 -dynamiclib -o "$t/version.dylib" "$t/version.c"; codesign --force --sign - "$t/version.dylib" 2> /dev/null
    rm -rf "$t/swapped.bundle"; cp -R "$plain" "$t/swapped.bundle"; cp "$t/version.dylib" "$t/next.dylib"
    said="$(ask "$t/swapped.bundle" V3DLOG=1 V3DCACHE="$t/others" GIVENSWAP="$t/next.dylib"$'\n'"$t/swapped.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib")" || said="it ended: $said"
    check "$(grep -q "was called" <<< "$said" && echo 1 || holds "is of another version than this plug-in" "$said")" "nothing of a compiler of another version is called" "$said"
    said="$(ask "$t/swapped.bundle" V3DLOG=1 V3DCACHE=)" || said="it ended: $said" # (and there from the start)
    check "$(grep -q "was called\|it ended" <<< "$said" && echo 1 || holds "is of another version than this plug-in" "$said")" "nor does a process end that finds one when it starts" "$said"
    [ "$bad" = 0 ] && echo "given: all through" || echo "given: $bad FAILED"
    [ "$bad" = 0 ]
}

case "${1:-}" in
collect) [ $# -ge 3 ] || fail "collect <to> <from>..."; shift; collect "$@";;
guest) echo "cd /private/var/folders; echo; echo BEGIN v3dasked; find . -name '*.v3dca' | tar -czf - -T - | base64 | fold -w 120; echo END v3dasked";;
make) [ $# -ge 2 ] || fail "make <folder>..."; shift; make_programs "$maker" "${BUNDLE:-$root/build/pi/BroadcomV3D71MTLDriver.bundle}" "$@";;
test) test_all;;
*) sed -n '5,17p' "$0"; exit 2;;
esac
