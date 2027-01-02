#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# compiler.sh: build/airc, the translator of Metal's shader functions with Mesa's compiler behind it, as a program for this Mac.
# Needs Mesa as tools/shaders.sh leaves it in build/mesa, and an LLVM whose bitcode reader takes Metal's modules: Homebrew's (llvm).
# LLVM: the folder of another one; "none": without build/airc, for a Mac that has no such LLVM. The plug-in's own needs none of it.
# tools/profile-flags.sh: with the profile that comes with the project, or none (PROFILE=none). PROFILE=make: only build/compiler/plugin-counted's library.
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; . tools/profile-flags.sh
llvm="${LLVM:-/opt/homebrew/opt/llvm}"
files=(ahead air arguments between carried columns counters exact fetching fold imageblocks known lanes32 links matrices mesh narrow commands tables_function mixing moving old onememory own_bytes own_words pipeline printing regions roots rows same room sharing still stitch tables_constant tiledata trips lasting turns unpack unset webs widths zeros) # compiler/*.c, all but airc.c
[ -f build/mesa/flags ] || { echo "compiler.sh: run tools/shaders.sh first: Mesa is not built" >&2; exit 1; }
# Mesa's source and its libraries for the plug-in must be of compiler/mesa.patch as it is: if they are not, nothing else says so
patched="$(shasum -a 256 compiler/mesa.patch | cut -c1-64)"
for mark in src/.broadcomv3d71 "plugin$counted/patched"; do
    [ ! -d "build/mesa/${mark%/*}" ] || [ "$(cat "build/mesa/$mark" 2>/dev/null)" = "$patched" ] \
        || { echo "compiler.sh: build/mesa/${mark%/*} is not of this compiler/mesa.patch: tools/shaders.sh, then tools/mesa-plugin.sh" >&2; exit 1; }
done
if [ -n "$counted" ]; then
    :
elif [ "$llvm" = none ]; then
    rm -f build/airc # one of other sources would be taken for this one
    echo "build/airc is left out (LLVM=none): build/compiler/plugin/airc does the same, without Mesa's assertions"
else
    [ -x "$llvm/bin/llvm-config" ] || { echo "compiler.sh: no LLVM in $llvm (set LLVM=)" >&2; exit 1; }
    libs=(broadcom/compiler/libbroadcom_compiler broadcom/qpu/libbroadcom_qpu broadcom/libbroadcom_v3d compiler/nir/libnir compiler/libcompiler
          util/libmesa_util util/libmesa_util_simd util/blake3/libblake3 c11/impl/libmesa_util_c11)
    # with the very flags of Mesa's own files: the layout of its structures depends on them
    flags=(); while IFS= read -r f; do flags+=("$f"); done < build/mesa/flags
    mkdir -p build/compiler; objects=()
    for name in "${files[@]}" airc; do
        (cd build/mesa/out && cc "${flags[@]}" -I"$llvm/include" -I"$root/compiler" -Wall -Wno-unused-function -c "$root/compiler/$name.c" -o "$root/build/compiler/$name.o")
        objects+=("build/compiler/$name.o")
    done
    archives=(); for lib in "${libs[@]}"; do archives+=("build/mesa/out/src/$lib.a"); done
    llvm_libs=(); read -r -a llvm_libs <<< "$("$llvm/bin/llvm-config" --libs bitreader core)"
    c++ "${objects[@]}" "${archives[@]}" -L"$("$llvm/bin/llvm-config" --libdir)" "${llvm_libs[@]}" -Wl,-rpath,"$("$llvm/bin/llvm-config" --libdir)" -lz -o build/airc
    echo "build/airc"
fi
# and once more from the libraries that the plug-in links (tools/llvm.sh, tools/mesa-plugin.sh), if they are there: for arm64e
# too, without Mesa's assertions, and with nothing of Homebrew's
mesa="build/mesa/plugin$counted"; out="build/llvm/out$counted"
if [ -f "$mesa/flags" ] && [ -f "$out/lib/libLLVMBitReader.a" ]; then
    for built in "$mesa" "$out"; do # a half with a profile and a half without is what nobody has counted
        # by the profile's name, which is made of its content: in a copy of the project its folder is another
        [ "$(sed 's#=[^ ]*/#=#' "$built/profile" 2>/dev/null)" = "$(sed 's#=[^ ]*/#=#' <<< "${profile[*]-}")" ] || { echo "compiler.sh: $built was built with another profile or none: tools/llvm.sh, tools/mesa-plugin.sh" >&2; exit 1; }
    done
    arch=(-arch arm64 -arch arm64e -mmacosx-version-min=26.5 -flto=thin ${profile[@]+"${profile[@]}"})
    flags=(); while IFS= read -r f; do flags+=("$f"); done < "$mesa/flags"
    into="build/compiler/plugin$counted"; library="build/compiler/libBroadcomV3D71Compiler.dylib"; [ -z "$counted" ] || library="$into/libBroadcomV3D71Compiler.dylib"
    mkdir -p "$into"; objects=(); shown=()
    for name in "${files[@]}" airc; do
        (cd "build/mesa/plugin-arm64e$counted" && xcrun clang "${arch[@]}" -O2 "${flags[@]}" -I"$root/build/llvm/src/llvm/include" -I"$root/$out/include" \
            -I"$root/compiler" -Wall -Wno-unused-function -c "$root/compiler/$name.c" -o "$root/$into/$name.o")
        objects+=("$into/$name.o"); [ "$name" = airc ] || shown+=("$into/$name.o")
    done
    # LLVM's hash for names and texts, without eor3 (SHA3), which a Cortex-A76 has not: before the libraries, so that theirs is not taken
    xcrun clang++ "${arch[@]}" -O2 -std=c++17 -fno-exceptions -fno-rtti -fvisibility=hidden -Xclang -target-feature -Xclang -sha3 -Ibuild/llvm/src/llvm/include \
        -I"$out/include" -c build/llvm/src/llvm/lib/Support/xxhash.cpp -o "$into/xxhash.o"
    objects+=("$into/xxhash.o"); shown+=("$into/xxhash.o")
    llvm_libs=(); for lib in BitReader Core BitstreamReader Remarks BinaryFormat TargetParser Support Demangle; do llvm_libs+=("$out/lib/libLLVM$lib.a"); done
    xcrun clang++ "${arch[@]}" -Wl,-dead_strip "${objects[@]}" "$mesa"/*.a "${llvm_libs[@]}" -o "$into/airc"
    echo "$into/airc: $(lipo -archs "$into/airc")"
    # The compiler as the plug-in loads it: a library that shows nothing but pipeline.h's functions, so that its LLVM and the
    # one in Metal's own frameworks never meet. tools/build-plugin.sh puts it into the bundle.
    printf '%s\n' _v3dc_pipeline_create _v3dc_pipeline_free _v3dc_function_keys _v3dc_patches _v3dc_keep_functions _v3dc_kernel_create _v3dc_stops_with _v3dc_breathes_with _v3dc_kernel_check _v3dc_kernel_width _v3dc_kernel_free _v3dc_kernel_dispatch _v3dc_unpack _v3dc_stitching _v3dc_with_layout _v3dc_description _v3dc_most_threads _v3dc_mesh_says > "$into/exports"
    # and what it says of itself: by which making of programs, of which sources and with which profile it is (struct v3dc_made)
    echo "$library is of the making $(/usr/bin/python3 -I tools/made.py write "$into/made.c" "$(sed -n 's#.*/\([0-9a-f]*\)\.profdata$#\1#p' <<< "${profile[0]:-}")")"
    xcrun clang "${arch[@]}" -O2 -Icompiler -c "$into/made.c" -o "$into/made.o"
    xcrun clang++ "${arch[@]}" -dynamiclib -Wl,-dead_strip -Wl,-exported_symbols_list,"$into/exports" \
        -install_name @loader_path/../Frameworks/libBroadcomV3D71Compiler.dylib "${shown[@]}" "$into/made.o" "$mesa"/*.a "${llvm_libs[@]}" -o "$library"
    strip -x "$library"
    /usr/bin/python3 -I tools/plainreturns.py "$library" # (no exception goes through it; tools/build-plugin.sh signs it)
    echo "$library: $(lipo -archs "$library"), $(stat -f %z "$library") bytes${profile[0]:+, ${profile[0]}}"
fi
