#!/bin/bash
# Copyright 2026 Alex Garcia
# SPDX-License-Identifier: Apache-2.0
#
# mesa-plugin.sh: Mesa's NIR and its compiler for this GPU as static libraries for arm64e and arm64, in build/mesa/plugin: what the
# plug-in links. tools/shaders.sh has to have fetched Mesa (build/mesa/src); its own build there (out) is for this Mac's tools, with
# Mesa's assertions on. Here they are off: an assertion would end the program that draws, which may be WindowServer.
# Mesa's build asks the preprocessor things, which takes one architecture at a time: two builds, joined with lipo.
# tools/profile-flags.sh: with the profile that comes with the project, or none (PROFILE=none).
set -euo pipefail; cd "$(dirname "$0")/.."; root="$PWD"; . tools/profile-flags.sh
[ -d build/mesa/src ] || { echo "mesa-plugin.sh: run tools/shaders.sh first: Mesa is not there" >&2; exit 1; }
# Its source must have the changes of compiler/mesa.patch as it is: a fault that they mend would else be in the libraries without a word
patched="$(shasum -a 256 compiler/mesa.patch | cut -c1-64)"
[ "$(cat build/mesa/src/.broadcomv3d71 2>/dev/null)" = "$patched" ] \
    || { echo "mesa-plugin.sh: build/mesa/src has another compiler/mesa.patch applied: remove build/mesa/src and run tools/shaders.sh" >&2; exit 1; }
cd build/mesa
export PATH="$PWD/venv/bin:/opt/homebrew/opt/bison/bin:/opt/homebrew/bin:$PATH" PKG_CONFIG_PATH="$PWD/nodrm/pc" CPATH="$PWD/nodrm/include"
libs=(broadcom/compiler/libbroadcom_compiler broadcom/qpu/libbroadcom_qpu broadcom/libbroadcom_v3d compiler/nir/libnir compiler/libcompiler
      util/libmesa_util util/libmesa_util_simd util/blake3/libblake3 c11/impl/libmesa_util_c11)
targets=(); for lib in "${libs[@]}"; do targets+=("src/$lib.a"); done
# -flto=thin: 4 to 10 % fewer instructions for a program compiled, counted on a Mac.
more=""; for flag in ${profile[@]+"${profile[@]}"}; do more+=", '$flag'"; done
for arch in arm64e arm64; do
    compiler="'-arch', '$arch', '-mmacosx-version-min=26.5', '-flto=thin'$more"; arch="$arch$counted"
    grep -qF "c = ['clang', $compiler]" "cross-$arch.txt" 2>/dev/null || rm -rf "plugin-$arch" # made with other flags
    grep -qF "regenerate $(pwd -P)/src " "plugin-$arch/build.ninja" 2>/dev/null || rm -rf "plugin-$arch" # a copy, which would compile the source that it was made for
    if [ ! -f "plugin-$arch/build.ninja" ]; then
        printf '%s\n' "[binaries]" "c = ['clang', $compiler]" "cpp = ['clang++', $compiler]" "objc = ['clang', $compiler]" \
            "objcpp = ['clang++', $compiler]" "ar = 'ar'" "strip = 'strip'" "pkg-config = 'pkg-config'" "[host_machine]" "system = 'darwin'" \
            "cpu_family = 'aarch64'" "cpu = '${arch%-*}'" "endian = 'little'" "[properties]" "needs_exe_wrapper = true" \
            "pkg_config_libdir = '$PWD/nodrm/pc'" > "cross-$arch.txt"
        rm -rf "plugin-$arch"
        meson setup "plugin-$arch" src --cross-file "cross-$arch.txt" --buildtype=release -Db_ndebug=true -Dgallium-drivers=v3d -Dvulkan-drivers= \
            -Dplatforms= -Dglx=disabled -Degl=disabled -Dgbm=disabled -Dopengl=true -Dgles1=disabled -Dgles2=disabled -Dllvm=disabled \
            -Dzstd=disabled -Dshader-cache=disabled -Dbuild-tests=false -Dtools= -Dxmlconfig=disabled -Dexpat=disabled > "setup-$arch.log" 2>&1 \
            || { grep -A4 ERROR "setup-$arch.log" | cut -c1-300; exit 1; }
    fi
    "$root/tools/slot.sh" ninja -C "plugin-$arch" "${targets[@]}" > "build-$arch.log" 2>&1 || { grep -A8 -E "error|FAILED" "build-$arch.log" | cut -c1-300 | head -40; exit 1; }
done
into="plugin$counted"; mkdir -p "$into"; rm -f "$into/patched"
for lib in "${libs[@]}"; do
    lipo -create "plugin-arm64e$counted/src/$lib.a" "plugin-arm64$counted/src/$lib.a" -output "$into/$(basename "$lib").a"
done
# the flags of Mesa's own files, for what is compiled against its headers: the layout of its structures depends on them
python - "plugin-arm64e$counted" > "$into/flags" <<'P'
import json, shlex, sys
c = next(c for c in json.load(open(sys.argv[1] + "/compile_commands.json")) if c["file"].endswith("compiler/nir_to_vir.c"))
print("\n".join(a for a in shlex.split(c["command"]) if a[:2] in ("-I", "-D", "-f", "-s") and not a.startswith("-fprofile")))
P
ls "$into"/*.a | while read -r lib; do printf '%s: %s\n' "build/mesa/$lib" "$(lipo -archs "$lib")"; done
echo "${profile[*]-}" > "$into/profile"; echo "$patched" > "$into/patched" # for tools/compiler.sh
