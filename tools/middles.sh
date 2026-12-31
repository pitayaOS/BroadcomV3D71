#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# middles.sh <soft.dylib>: whether a lookup with linear filters is where an Apple GPU puts it, to the nearest 1/256 of a pixel (tools/middles.m), in 16-bit floats whose pixels beside the place are
# infinities: this Mac's GPU, which has to give what the test takes for right, and our plug-in on the V3D in software, for both chips, also with programs for known numbers. Then what macOS 26's
# icons do (tools/middles.m "kept"), and places that the vertices hand on as they are, which have it from them for every format (compiler/carried.c). Then the plug-in is broken on purpose, each time in one way, which has to be found; the first is how it was before. PLANTED=no: without these.
# V3DBUNDLE=<another plug-in>. On a Pi: copy build/middles/middles and middles.metallib there and run "./middles middles.metallib".
set -euo pipefail; cd "$(dirname "$0")/.."; ulimit -f 4000000
[ $# = 1 ] || { sed -n '5,9p' "$0"; exit 2; }
soft="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; work=build/middles; mkdir -p "$work"; failed=0
xcrun metal -mmacosx-version-min=26.0 -o "$work/middles.metallib" tools/middles.metal
xcrun clang -arch arm64 -mcpu=cortex-a76 -mmacosx-version-min=26.0 -fobjc-arc -O1 -Wall -Wextra -Werror -framework Foundation -framework Metal tools/middles.m -o "$work/middles"
ours() { # <name> <plug-in> <what the environment has, or -->... -- <group>...
    local name="$1" bundle="$2" own=(); shift 2
    while [ "$1" != -- ]; do own+=("$1"); shift; done; shift
    # (env is the last before the program: what else belongs to macOS takes the inserted library away)
    perl -e 'alarm 400; exec @ARGV' env V3DCACHE= V3DLOG=1 V3DPATCH=10 V3DBUNDLE="$bundle" ${own[@]+"${own[@]}"} DYLD_INSERT_LIBRARIES="$soft" "$work/middles" "$work/middles.metallib" "$@" \
        > "$work/$name.txt" 2> "$work/$name.log" && grep -q "VideoCore" "$work/$name.txt"
}
"$work/middles" "$work/middles.metallib" > "$work/mac.txt" || { echo "middles: FAILED: this Mac's GPU does it in another way than tools/middles.m takes for right: $(grep -m 1 WRONG "$work/mac.txt")"; exit 1; }
bundle="${V3DBUNDLE:-$PWD/build/BroadcomV3D71MTLDriver.bundle}"; unset V3DBUNDLE
for way in "ten V3DNOTHING=1" "seven V3DPATCH=7" "known V3DKNOWNNOW="; do
    read -r name environment <<< "$way"
    ours "$name" "$bundle" "$environment" -- || { echo "middles: FAILED: $name: $(grep -m 1 WRONG "$work/$name.txt" || tail -1 "$work/$name.txt")"; failed=1; }
done
# <name>@<file>@<what is there>@<and with the mistake>@<the group that finds it>
planted=(
    'a place is cut, as it was before@BroadcomV3D71Arguments.m@return side != 0 ? 1.0f / (512 * (float)side) : 0;@return 0;@linear'
    'twice as much is added@BroadcomV3D71Arguments.m@1.0f / (512 * (float)side)@1.0f / (256 * (float)side)@linear'
    'the nearest pixel is put elsewhere, too@BroadcomV3D71Arguments.m@filters = sampling->way == V3DC_WAY_MIX ? filtersOf(sampling) : 0;@filters = filtersOf(sampling) | kBoth;@nearest'
    'the height is taken for the width@BroadcomV3D71Arguments.m@axis == 0 ? texture.width : axis == 1@axis == 1 ? texture.width : axis == 0@linear'
    'the depth is forgotten@BroadcomV3D71Arguments.m@: texture.depth;@: 0;@deep'
    'the last small floats are forgotten@BroadcomV3D71Arguments.h@type >= 16 && type <= 20;@type >= 16 && type <= 18;@formats'
    'a sampler of the functions own is not asked@BroadcomV3D71Arguments.m@filters = sampling.way == V3DC_WAY_MIX ? filtersOf(&sampling) : 0;@filters = 0;@functions'
    'kernels are forgotten@BroadcomV3D71Compute.m@halves |= BroadcomV3D71IsSmallFloat(sampled[i].type) && !sampled[i].cube ? 1u << i : 0;@@functions'
    'draws are forgotten@BroadcomV3D71RenderPass.m@*halves |= (uint32_t)k->halves << index;@@kept'
    'the vertices add nothing@BroadcomV3D71Arguments.m@!= kBoth ? 0 : sampling.pixels ? 1.0f / 512 : BroadcomV3D71StepOf(textures->textures[buffer], value & 255);@!= kBoth ? 0 : 0;@window'
    'the vertices add twice as much@BroadcomV3D71Arguments.m@!= kBoth ? 0 : sampling.pixels ? 1.0f / 512 : BroadcomV3D71StepOf(textures->textures[buffer], value & 255);@!= kBoth ? 0 : 2 * (sampling.pixels ? 1.0f / 512 : BroadcomV3D71StepOf(textures->textures[buffer], value \& 255));@handed'
    'the vertices move the nearest pixel@BroadcomV3D71Arguments.m@return sampling.way != V3DC_WAY_MIX || (filtersOf(&sampling) & kBoth) != kBoth ? 0 :@return@handed'
    'the vertices do not see that another texture is set@BroadcomV3D71RenderPass.m@self->_lastWords[k].changed |= what & kBroadcomV3D71StreamTextures;@@handed'
    'the vertices add across what is for down@BroadcomV3D71Arguments.m@BroadcomV3D71StepOf(textures->textures[buffer], value & 255);@BroadcomV3D71StepOf(textures->textures[buffer], !(value \& 255));@handed'
    'a place that is used for something else, too, is moved@carried.c@			if (cell->state == ONE && memcmp(&cell->is, &is, sizeof(is)) != 0)@			if (false)@handed'
    'a place that is a colour, too, is moved@carried.c@					if (taken)@					if (false)@handed'
    'vertex functions are forgotten@BroadcomV3D71RenderPass.m@_vertexNamed, unmixed[0], halves[0], &both[0]);@_vertexNamed, unmixed[0], 0, \&both[0]);@vertices'
)
compiler() { # <folder>: the compiler's library once more, for this Mac alone, with the one file of <folder>/source that is another (as tools/compiler.sh builds it)
    local flags=() mesa="$PWD/build/mesa/plugin" libs=() lib; while IFS= read -r f; do flags+=("$f"); done < "$mesa/flags"
    (cd build/mesa/plugin-arm64 && xcrun clang -arch arm64 -mmacosx-version-min=26.5 -flto=thin -O2 "${flags[@]}" -I"$OLDPWD/build/llvm/src/llvm/include" -I"$OLDPWD/build/llvm/out/include" -I"$OLDPWD/compiler" \
        -w -c "$OLDPWD/$1/source/$file" -o "$OLDPWD/$1/other.o") || return 1
    for lib in BitReader Core BitstreamReader Remarks BinaryFormat TargetParser Support Demangle; do libs+=("build/llvm/out/lib/libLLVM$lib.a"); done
    local objects=() o; for o in build/compiler/plugin/*.o; do case "${o##*/}" in airc.o) ;; "${file%.c}.o") objects+=("$1/other.o");; *) objects+=("$o");; esac; done
    xcrun clang++ -arch arm64 -mmacosx-version-min=26.5 -flto=thin -dynamiclib -Wl,-dead_strip -Wl,-exported_symbols_list,build/compiler/plugin/exports \
        -install_name @loader_path/../Frameworks/libBroadcomV3D71Compiler.dylib "${objects[@]}" "$mesa"/*.a "${libs[@]}" -o "$1/it.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib" 2> "$1/linked.txt"
}
plant() { # <number>
    local name file from to group folder="$work/planted$1"; IFS=@ read -r name file from to group <<< "${planted[$1]}"
    rm -rf "$folder"; mkdir -p "$folder"; cp -R BroadcomV3D71MTLDriver "$folder/source"; cp -R "$bundle" "$folder/it.bundle"; case "$file" in *.c) cp "compiler/$file" "$folder/source/$file";; esac
    python3 -I - "$folder/source/$file" "$from" "${to//\\/}" <<'END' || return 3
import sys
path, old, new = sys.argv[1:]; text = open(path).read()
if text.count(old) != 1: sys.exit(f"middles.sh: {old!r} is there {text.count(old)} times")
open(path, "w").write(text.replace(old, new))
END
    if [ -e "compiler/$file" ]; then compiler "$folder" || return 3; codesign --force --sign - "$folder/it.bundle/Contents/Frameworks/libBroadcomV3D71Compiler.dylib" 2> /dev/null; rm -f "$folder/source/$file"; fi
    xcrun clang -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -mmacosx-version-min=26.5 -arch arm64 -O1 -w -fobjc-arc -fmodules -bundle -framework Foundation -framework Metal -framework IOKit \
        -framework IOSurface -IBroadcomV3D71 -I"$folder/source" -I"$folder/source/mesa" -Icompiler -o "$folder/it.bundle/Contents/MacOS/BroadcomV3D71MTLDriver" "$folder"/source/*.m "$folder"/source/*.c || return 3
    codesign --force --sign - "$folder/it.bundle" 2> /dev/null
    local code=0; ours "planted$1" "$PWD/$folder/it.bundle" -- "$group" || code=1
    rm -rf "$folder"; [ $code = 1 ] && grep -q "^WRONG" "$work/planted$1.txt" && grep -q "VideoCore" "$work/planted$1.txt"
}
if [ "${PLANTED:-yes}" != no ] && [ $failed = 0 ]; then
    for ((k = 0; k < ${#planted[@]}; k += 3)); do
        running=()
        for ((n = k; n < k + 3 && n < ${#planted[@]}; n++)); do plant "$n" & running+=("$!"); done
        n=$k
        for one in "${running[@]}"; do
            if wait "$one"; then echo "planted: ${planted[$n]%%@*}: found"; else echo "planted: ${planted[$n]%%@*}: NOT FOUND, or not planted"; failed=1; fi
            n=$((n + 1))
        done
    done
fi
[ $failed = 0 ] && echo "$(tail -1 "$work/ten.txt"), by this Mac's GPU and by ours in three ways" || { echo "middles: FAILED"; exit 1; }
