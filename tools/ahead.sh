#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# ahead.sh [<another libBroadcomV3D71Compiler.dylib>]: the functions of tools/ahead.metal, with and without leave to read ahead of their branches: how long their
# programs are, how far they read, and that build/qpu-run gets the same pixels to the last bit. With another library (signed), the pixels of its programs too:
# for a state of the compiler that has v3dc_options.fragment_near. Needs the built plug-in, whose compiler it takes, and no GPU.
set -euo pipefail; cd "$(dirname "$0")/.."
work=build/ahead-work library=build/BroadcomV3D71MTLDriver.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib; rm -rf "$work"; mkdir -p "$work"
[ -x build/qpu-run ] || bash tools/qpu-run.sh
cc -O2 -Wall -Icompiler -o build/qpu-fragment tools/qpu-fragment.c
xcrun metal -w -mmacosx-version-min=26.0 -o "$work/ahead.metallib" tools/ahead.metal
python3 tools/metallib.py "$work/ahead.metallib" "$work" > /dev/null
wrong=0
say() { echo "ahead.sh: $1"; wrong=1; }
# try <function> <name of the try> <library> [near|floats]...: its counts, and the pixels of three jobs
try() {
    local f="$1" n="$2" l="$3" seed; shift 3
    V3DC_ALONE=1 build/qpu-fragment "$l" "$work/corners.bc" "$work/$f.bc" "$work/$f-$n-" 3 "$@"
    for seed in 1 2 3; do build/qpu-run "" "$work/$f-$n-$seed.txt" > /dev/null; done
}
for path in "$work"/[!k]_*.bc; do  # (k_two is for tools/kept.c)
    f="$(basename "$path" .bc)"
    for into in "" floats; do
        read -r far _ aside _ ahead _ <<< "$(try "$f" "far$into" "$library" ${into:+"$into"})"
        read -r near _ _ _ none _ <<< "$(try "$f" "near$into" "$library" near ${into:+"$into"})"
        echo "$f${into:+, $into}: $near instructions, $far with what lies ahead (up to byte $ahead), $aside bytes put aside"
        [ -n "$far" ] && [ -n "$near" ] || { say "$f did not come out of the compiler"; continue; }
        [ "$none" = 0 ] || say "$f reads ahead up to byte $none though it may not"
        case "$f" in
            s_film) [ "$far" -lt "$near" ] && [ "$ahead" = 64 ] || say "$f is not shorter for reading ahead up to byte 64" ;;
            o_film) [ "$far" -lt "$near" ] && [ "$ahead" = 28 ] || say "$f is not shorter for reading ahead up to byte 28, or reads the buffer that may be missing" ;;
            t_blur) [ "$aside" = 0 ] || say "$f puts $aside bytes aside" ;;
        esac
        for seed in 1 2 3; do cmp -s "$work/$f-far$into-$seed.txt.out.raw" "$work/$f-near$into-$seed.txt.out.raw" || say "$f: other pixels for reading ahead (job $seed)"; done
        if [ $# -gt 0 ]; then
            try "$f" "other$into" "$1" near ${into:+"$into"}
            for seed in 1 2 3; do cmp -s "$work/$f-far$into-$seed.txt.out.raw" "$work/$f-other$into-$seed.txt.out.raw" || say "$f: other pixels than $1 (job $seed)"; done
        fi
    done
done
cc -O2 -Wall -Icompiler -o build/kept tools/kept.c
V3DC_ALONE=1 build/kept "$library" "$work/corners.bc" "$work/k_two.bc" "$work/k_shape.bc" "$work/k_clock.bc" || say "programs for contents are not as they should be"
[ "$wrong" = 0 ] && echo "ahead.sh: all as it should be"
exit "$wrong"
